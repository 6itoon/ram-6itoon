//
//  LoginViewModel.swift
//  GetMoreRam
//
//  Created by s s on 2025/3/15.
//
import SwiftUI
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

    /// Whether the current attempt got as far as sending a 2FA code.
    private var didSubmitCode = false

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
        didSubmitCode = true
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
            AnisetteDataHelper.shared.loggingFunc = nil
        }

        let appleID = self.appleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = self.password
        guard !appleID.isEmpty, !password.isEmpty else {
            throw "Enter your Apple ID and password.".loc
        }

        do {
            logging(text: "Signing in…")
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

    /// Apple refuses about half of all newly made anisette identities since
    /// December 2026; whether it takes one is chance, so another is made.
    /// (Measured by SideInstaller, which gives up after six too.)
    private static let maxIdentities = 6

    private func signInRetrying(appleID: String, password: String) async throws -> (Account, AppleAPISession) {
        didSubmitCode = false
        var identitiesRefused = 0
        var retriedClient = false
        var retriedData = false
        while true {
            do {
                return try await signIn(appleID: appleID, password: password)
            } catch let error as AppleAPIError {
                try checkCancellation()
                switch error {
                case .customError(code: -29004, message: _) where identitiesRefused + 1 < Self.maxIdentities:
                    identitiesRefused += 1
                    AnisetteDataHelper.shared.log("Apple refused this identity (-29004), making another (\(identitiesRefused + 1)/\(Self.maxIdentities))")
                    AnisetteDataHelper.shared.resetADI()
                case .customError(code: -22410, message: _) where !retriedClient:
                    // The identity was made as another client, e.g. by SideStore.
                    retriedClient = true
                    AnisetteDataHelper.shared.log("The identity doesn't fit this client (-22410), making another")
                    AnisetteDataHelper.shared.resetADI()
                case .invalidAnisetteData where didSubmitCode && !retriedData:
                    // Typing the code can take longer than the one-time
                    // password lives. This device is trusted by then, so
                    // fresh data is enough.
                    retriedData = true
                    AnisetteDataHelper.shared.log("Anisette data expired while entering the code, trying again")
                default:
                    throw error
                }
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
        let anisetteData = try await anisetteDataFromAnyServer()
        try checkCancellation()
        return try await AppleAPI.shared.authenticate(appleID: appleID, password: password, anisetteData: anisetteData) { [weak self] completionHandler in
            guard let self else {
                completionHandler(nil)
                return
            }

            await self.prepareForVerification(using: completionHandler)
        }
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
