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
    
    private var verificationCodeHandler: ((String?) -> Void)?
    private var isAuthenticationCancellationRequested = false
    
    func submitVerificationCode() {
        guard !isVerificationCodeSubmitting,
              let verificationCodeHandler else { return }

        self.verificationCodeHandler = nil
        isVerificationCodeSubmitting = true
        verificationCodeHandler(verificationCode)
    }

    func cancelAuthentication() {
        guard isLoginInProgress else { return }

        isAuthenticationCancellationRequested = true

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
        
        func logging(text: String) {
            LogStore.shared.append(text)
            Task { @MainActor [weak self] in
                self?.logs.append("\(text)\n")
            }
        }
        
        AnisetteDataHelper.shared.loggingFunc = { text in
            Task { @MainActor [weak self] in
                self?.logs.append("\(text)\n")
            }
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
            let anisetteData = try await AnisetteDataHelper.shared.getAnisetteData()

            let (account, session) = try await AppleAPI.shared.authenticate(appleID: appleID, password: password, anisetteData: anisetteData) { [weak self] completionHandler in
                guard let self else {
                    completionHandler(nil)
                    return
                }

                await self.prepareForVerification(using: completionHandler)
            }

            guard !isAuthenticationCancellationRequested else {
                throw CancellationError()
            }

            logging(text: "Successfully signed in")

            DataManager.shared.model.account = account
            DataManager.shared.model.session = session
            Keychain.shared.appleIDEmailAddress = appleID
            Keychain.shared.appleIDPassword = password

            let teams = try await fetchTeams(for: account, session: session)
            logging(text: "Successfully fetched \(teams.count) team(s)")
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
    
    func fetchTeams(for account: Account, session: AppleAPISession) async throws -> [Team]
    {

        let fetchedTeams = try await AppleAPI.shared.fetchTeamsForAccount(account: account, session: session)
        guard !fetchedTeams.isEmpty else {
            throw "Unable to Fetch Team!"
        }
        
        return fetchedTeams
    }
}
