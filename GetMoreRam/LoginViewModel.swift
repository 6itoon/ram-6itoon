//
//  LoginViewModel.swift
//  GetMoreRam
//
//  Created by s s on 2025/3/15.
//
import SwiftUI
import UIKit
import StosSign_API
import StosSign_Auth
import StosSign_Common

@MainActor
class LoginViewModel: ObservableObject {
    @Published var appleID = ""
    @Published var password = ""
    @Published var needVerificationCode = false
    @Published var verificationCode = ""
    @Published var loginModalShow = false
    @Published var teamSelectionShow = false
    @Published var isLoginInProgress = false
    @Published private(set) var isVerificationCodeSubmitting = false
    @Published var logs = ""
    @Published var availableTeams: [Team] = []
    /// The Apple ID in the keychain. Kept here because the settings screen
    /// redraws often and a keychain read each time is slow.
    @Published private(set) var savedAppleID: String?

    /// What a long sign-in is busy with.
    @Published private(set) var progress = ""

    private var verificationCodeHandler: ((String?) -> Void)?
    private var isAuthenticationCancellationRequested = false
    
    init() {
        reloadSavedAppleID()
    }

    func reloadSavedAppleID() {
        savedAppleID = Keychain.shared.hasSavedCredentials ? Keychain.shared.appleIDEmailAddress : nil
    }

    /// The code in plain 0-9 digits. A Persian or Arabic keyboard types ۱۲۳,
    /// which Apple rejects as a wrong code.
    var normalizedVerificationCode: String {
        verificationCode.compactMap { character in
            guard character.isNumber, let value = character.wholeNumberValue, value < 10 else { return nil }
            return String(value)
        }.joined()
    }

    func submitVerificationCode() {
        guard !isVerificationCodeSubmitting,
              let verificationCodeHandler else { return }

        self.verificationCodeHandler = nil
        isVerificationCodeSubmitting = true
        verificationCodeHandler(normalizedVerificationCode)
    }

    func cancelAuthentication() {
        guard isLoginInProgress else { return }

        isAuthenticationCancellationRequested = true
        // Stop now rather than after the server's timeout, which would keep
        // the sign-in button disabled.
        AnisetteDataHelper.shared.abandonCurrentRequest()

        let verificationCodeHandler = verificationCodeHandler
        self.verificationCodeHandler = nil
        needVerificationCode = false
        verificationCode = ""
        isVerificationCodeSubmitting = false

        verificationCodeHandler?(nil)
    }
    
    func authenticate() async throws -> Bool {
        if isLoginInProgress {
            return false
        }
        
        logs = ""
        isLoginInProgress = true
        isAuthenticationCancellationRequested = false
        
        let show: (String) -> Void = { [weak self] text in
            let line = LogRedactor.redact(text) + "\n"
            Task { @MainActor [weak self] in
                self?.logs.append(line)
            }
        }
        AnisetteDataHelper.shared.loggingFunc = show

        func logging(text: String) {
            LogStore.shared.append(text)
            show(text)
        }

        defer {
            verificationCodeHandler = nil
            needVerificationCode = false
            verificationCode = ""
            isLoginInProgress = false
            isVerificationCodeSubmitting = false
            isAuthenticationCancellationRequested = false
            progress = ""
            UIApplication.shared.isIdleTimerDisabled = false
            AnisetteDataHelper.shared.loggingFunc = nil
        }

        let appleID = AppleSignIn.cleaned(appleID: self.appleID)
        let password = self.password
        guard !appleID.isEmpty, !password.isEmpty else {
            throw "Enter your Apple ID and password.".loc
        }

        do {
            logging(text: "Signing in…")
            // Finding an identity Apple takes can last a few minutes.
            UIApplication.shared.isIdleTimerDisabled = true
            // Ask the server again which client Apple accepts; it can change
            // while the app stays open.
            AnisetteDataHelper.shared.abandonCurrentRequest()
            AnisetteDataHelper.shared.resetClientInfo()
            let (account, session) = try await signInRetrying(appleID: appleID, password: password)

            try checkCancellation()
            logging(text: "Successfully signed in")
            Keychain.shared.appleIDEmailAddress = appleID
            Keychain.shared.appleIDPassword = password
            reloadSavedAppleID()

            let teams = try await fetchTeams(for: account, session: session)
            try checkCancellation()
            logging(text: "Successfully fetched \(teams.count) team(s)")

            DataManager.shared.model.account = account
            DataManager.shared.model.session = session
            availableTeams = teams

            // Only forget what was typed once it worked, so a failed attempt
            // can be retried without typing everything again.
            self.password = ""
            return true
        } catch {
            if isAuthenticationCancellationRequested {
                throw CancellationError()
            }
            logging(text: "Sign-in failed: \(error.localizedDescription)")
            throw error
        }
    }

    private func checkCancellation() throws {
        if isAuthenticationCancellationRequested { throw CancellationError() }
    }

    /// Apple refuses most newly made anisette identities with -29004: half of
    /// them on 2026-12-24, eleven in twelve the day after (measured by
    /// SideInstaller). Which ones is chance, so others are made, up to this
    /// many on each of two servers. The one Apple takes is kept.
    private static let maxIdentities = 20

    private func signInRetrying(appleID: String, password: String) async throws -> (Account, AppleAPISession) {
        var identities = 1
        var onSecondServer = false
        var retriedClient = false
        while true {
            do {
                return try await signIn(appleID: appleID, password: password)
            } catch let AppleAPIError.customError(code, message) where code == -29004 || (code == -22410 && !retriedClient) {
                try checkCancellation()
                if code == -22410 {
                    // The identity was made as another client, e.g. by SideStore.
                    retriedClient = true
                } else {
                    identities += 1
                }
                if identities > Self.maxIdentities {
                    let model = DataManager.shared.model
                    let current = AnisetteServers.normalized(model.anisetteServerURL)
                    AnisetteDataHelper.shared.resetADI()
                    guard !onSecondServer, AnisetteServers.library(of: current) != .unknown,
                          let next = presetAnisetteServers.first(where: { $0.library.isMac && $0.url != current }) else {
                        throw AppleAPIError.customError(code: code, message: message)
                    }
                    onSecondServer = true
                    identities = 1
                    // Not reset below: this kind of server may have an
                    // identity saved that Apple took before.
                    AnisetteDataHelper.shared.log("Moving on to \(next.name)")
                    model.applyAnisetteServer(next.url)
                    continue
                }
                AnisetteDataHelper.shared.log("Apple refused this identity (\(code)), making another (\(identities)/\(Self.maxIdentities))")
                progress = "Apple refuses most new device identities at the moment. Trying another… (%d)".localizeWithFormat(identities + (onSecondServer ? Self.maxIdentities : 0))
                AnisetteDataHelper.shared.resetADI()
            }
        }
    }

    /// Anisette data from the chosen server, or from the next recommended one
    /// if it doesn't answer. A server typed in by hand is never replaced.
    private func anisetteDataFromAnyServer() async throws -> AnisetteData {
        let model = DataManager.shared.model
        let chosen = model.anisetteServerURL
        var tried: [String] = []
        var firstError: Error?
        while true {
            do {
                return try await AnisetteDataHelper.shared.getAnisetteData(forSignIn: true)
            } catch {
                try checkCancellation()
                firstError = firstError ?? error
                tried.append(AnisetteServers.normalized(model.anisetteServerURL))
                AnisetteDataHelper.shared.log("\(model.anisetteServerURL) failed: \(error.localizedDescription)")
                let next = presetAnisetteServers.first { $0.library.isMac && !tried.contains($0.url) }
                guard AnisetteServers.library(of: chosen) != .unknown, tried.count < 5, let next else {
                    model.applyAnisetteServer(chosen)
                    throw firstError ?? error
                }
                AnisetteDataHelper.shared.log("Trying \(next.name)")
                model.applyAnisetteServer(next.url)
            }
        }
    }

    private func signIn(appleID: String, password: String) async throws -> (Account, AppleAPISession) {
        try await AppleSignIn.signIn(appleID: appleID, password: password, anisette: {
            let anisetteData = try await anisetteDataFromAnyServer()
            try checkCancellation()
            return anisetteData
        }, refreshed: {
            try? await AnisetteDataHelper.shared.getAnisetteData()
        }, verificationHandler: { [weak self] completionHandler in
            guard let self else {
                completionHandler(nil)
                return
            }

            await self.prepareForVerification(using: completionHandler)
        })
    }

    /// Fills the form from the saved Apple ID, if there is one.
    func loadSavedCredentials() {
        guard let email = Keychain.shared.appleIDEmailAddress,
              let password = Keychain.shared.appleIDPassword else { return }
        let typed = appleID.trimmingCharacters(in: .whitespacesAndNewlines)
        // Don't overwrite a different Apple ID someone started typing.
        guard typed.isEmpty || typed.caseInsensitiveCompare(email) == .orderedSame else { return }
        appleID = email
        if self.password.isEmpty { self.password = password }
    }

    private func prepareForVerification(using handler: @escaping (String?) -> Void) {
        guard !isAuthenticationCancellationRequested else {
            handler(nil)
            return
        }

        verificationCodeHandler = handler
        verificationCode = ""
        progress = ""
        needVerificationCode = true
        isVerificationCodeSubmitting = false
    }
    
    private func fetchTeams(for account: Account, session: AppleAPISession) async throws -> [Team]
    {
        do {
            return try await AppleAPI.shared.fetchTeamsForAccount(account: account, session: session)
        } catch AppleAPIError.noTeams {
            throw "This Apple ID has no developer team. Open developer.apple.com/account once and accept the agreement.".loc
        }
    }
}
