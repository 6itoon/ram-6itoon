//
//  SettingsView.swift
//  ram 6itoon
//

import SwiftUI
import UniformTypeIdentifiers
import UIKit
import StosSign_API
import StosSign_Auth
import StosSign_Common

struct SettingsView: View {

    @StateObject var viewModel : LoginViewModel
    @EnvironmentObject private var sharedModel : SharedModel

    @State private var errorShow = false
    @State private var errorInfo = ""
    @State private var loginErrorShow = false
    @State private var loginErrorInfo = ""
    @State private var chooseTeamAfterLogin = false
    @State private var confirmResetIdentity = false
    @State private var pendingServerURL: String?
    @State private var importResultShow = false
    @State private var importResultInfo = ""
    @State private var isImportingSideStoreAccount = false
    @State private var customServerText = ""
    @State private var showCustomServerAlert = false
    @State private var showServerTester = false
    @State private var showClientInfoAlert = false
    @State private var clientInfoText = ""
    @State private var confirmCleanUp = false
    @State private var toast: String?
    @Environment(\.openURL) private var openURL

    private var selectedPreset: AnisetteServerOption? {
        let current = AnisetteServers.normalized(sharedModel.anisetteServerURL).lowercased()
        return presetAnisetteServers.first { !$0.isCustom && AnisetteServers.normalized($0.url).lowercased() == current }
    }

    private var selectedServerIsCustom: Bool { selectedPreset == nil }

    private var selectedServerName: String {
        selectedPreset?.name ?? "Custom".loc
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    var body: some View {
        screenWithAlerts
        .sheet(isPresented: $viewModel.loginModalShow, onDismiss: {
            viewModel.cancelAuthentication()
            // Only now: a sheet asked for while another is closing never opens.
            if chooseTeamAfterLogin {
                chooseTeamAfterLogin = false
                viewModel.teamSelectionShow = true
            }
        }) {
            loginModal
        }
        .sheet(isPresented: $viewModel.teamSelectionShow, onDismiss: {
            // Swiped away without choosing.
            if !sharedModel.isLogin { cancelTeamSelection() }
        }) {
            teamSelectionView
        }
        .confirmationDialog("Change server?".loc,
                            isPresented: Binding(get: { pendingServerURL != nil }, set: { if !$0 { pendingServerURL = nil } }),
                            titleVisibility: .visible, presenting: pendingServerURL) { url in
            Button("Change and sign out".loc, role: .destructive) { applyServer(url) }
            Button("Cancel".loc, role: .cancel) {}
        } message: { _ in
            Text("Your sign-in belongs to the current kind of server. After this change you need to sign in again.".loc)
        }
        .confirmationDialog("Reset Anisette Identity".loc, isPresented: $confirmResetIdentity, titleVisibility: .visible) {
            Button("Reset and sign out".loc, role: .destructive) { resetIdentity() }
            Button("Cancel".loc, role: .cancel) {}
        } message: {
            Text("You need to sign in again afterwards, with a new verification code.".loc)
        }
    }

    private var screen: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    header.cascadeItem(0)
                    accountCard.cascadeItem(1)
                    anisetteCard.cascadeItem(2)
                    sourceCard.cascadeItem(3)
                    remindersCard.cascadeItem(4)
                    troubleshootingCard.cascadeItem(5)
                    creditsCard.cascadeItem(6)
                    Text("ram 6itoon %@".localizeWithFormat(appVersion))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(20)
            }
            .statusBarFade()
            .background(AppBackground())
            .toolbar(.hidden, for: .navigationBar)
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(.ultraThinMaterial))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth, value: toast)
        .sheet(isPresented: $showServerTester) {
            ServerTesterView()
                .environmentObject(sharedModel)
        }
    }

    private var screenWithAlerts: some View {
        screen
        .alert("Client Info".loc, isPresented: $showClientInfoAlert) {
            TextField("<MacBookPro18,3> <Mac OS X;…>", text: $clientInfoText)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
            Button("Save".loc) {
                sharedModel.applyCustomClientInfo(clientInfoText)
                showToast("Saved".loc)
            }
            Button("Automatic".loc) {
                sharedModel.applyCustomClientInfo("")
                showToast("Client Info: Automatic".loc)
            }
            Button("Cancel".loc, role: .cancel) {}
        } message: {
            Text("Leave empty for Automatic (recommended). Automatic reports a Mac on macOS 26.6 spelled “Mac OS X”, which Apple accepts.".loc)
        }
        .confirmationDialog("Clean Up Keychain".loc, isPresented: $confirmCleanUp, titleVisibility: .visible) {
            Button("Clean Up Keychain".loc, role: .destructive) { cleanUp() }
            Button("Cancel".loc, role: .cancel) {}
        } message: {
            Text("This signs you out and forgets the saved Apple ID and every anisette identity.".loc)
        }
        .alert("Custom Server".loc, isPresented: $showCustomServerAlert) {
            TextField("https://…", text: $customServerText)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
                .keyboardType(.URL)
            Button("OK".loc) {
                do {
                    changeServer(try AnisetteServers.validate(customServerText))
                } catch {
                    presentError(error.localizedDescription)
                }
            }
            Button("Cancel".loc, role: .cancel) {}
        } message: {
            Text("Enter a full Anisette V3 server URL".loc)
        }
        .alert("Error".loc, isPresented: $errorShow){
            Button("OK".loc, action: {})
        } message: {
            Text(errorInfo)
        }
        .alert("SideStore Account".loc, isPresented: $importResultShow){
            Button("OK".loc, action: {})
        } message: {
            Text(importResultInfo)
        }
        .fileImporter(
            isPresented: $isImportingSideStoreAccount,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            importSideStoreAccount(result)
        }
    }

    // MARK: Sections

    private var header: some View {
        BrandHeader(useAppIcon: true,
                    title: "ram 6itoon",
                    subtitle: "Increased Memory Limit".loc) {
            StatusPill(
                text: sharedModel.isLogin ? "Signed in".loc : "Not signed in".loc,
                systemImage: sharedModel.isLogin ? "checkmark.seal.fill" : "person.crop.circle.badge.xmark",
                color: sharedModel.isLogin ? .green : .orange
            )
        }
    }

    private var accountCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle(title: "Account".loc, systemImage: "person.crop.circle.fill")

                if sharedModel.isLogin {
                    infoRow(systemImage: "envelope.fill", title: "Email".loc, value: sharedModel.account?.appleID ?? "—")
                    infoRow(systemImage: "person.3.fill", title: "Team ID".loc, value: sharedModel.team?.identifier ?? "—")
                    if let team = sharedModel.team {
                        infoRow(systemImage: "tag.fill", title: "Team".loc,
                                value: "\(team.name) · \(teamTypeDescription(team.type))")
                    }

                    Button(role: .destructive) {
                        signOut()
                    } label: {
                        Label("Sign Out".loc, systemImage: "rectangle.portrait.and.arrow.right")
                    }
                    .buttonStyle(SecondaryButtonStyle(tint: .red))
                } else {
                    Button {
                        viewModel.loadSavedCredentials()
                        viewModel.loginModalShow = true
                    } label: {
                        Label(viewModel.savedAppleID != nil ? "Sign in again".loc : "Sign in".loc,
                              systemImage: "person.crop.circle.badge.plus")
                    }
                    .buttonStyle(PrimaryButtonStyle())

                    if let saved = viewModel.savedAppleID {
                        Text("Saved Apple ID: %@".localizeWithFormat(saved))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        isImportingSideStoreAccount = true
                    } label: {
                        Label("Import SideStore Account".loc, systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
    }

    private func infoRow(systemImage: String, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            IconBadge(systemImage: systemImage)
            Text(title)
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var anisetteCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "Anisette".loc, systemImage: "server.rack")

                Menu {
                    ForEach(presetAnisetteServers) { server in
                        Button {
                            if server.isCustom {
                                customServerText = selectedServerIsCustom ? sharedModel.anisetteServerURL : ""
                                showCustomServerAlert = true
                            } else {
                                changeServer(server.url)
                            }
                        } label: {
                            let selected = server.isCustom ? selectedServerIsCustom : (server.id == selectedPreset?.id)
                            let title = server.isCustom ? "Custom…".loc : "\(server.name) · \(server.library.label)"
                            if selected {
                                Label(title, systemImage: "checkmark")
                            } else {
                                Text(title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text("Anisette Server".loc)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.primary)
                        Spacer(minLength: 8)
                        Text(selectedServerName)
                            .font(.subheadline)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .fieldBackground()
                }

                HStack(spacing: 8) {
                    let library = AnisetteServers.library(of: sharedModel.anisetteServerURL)
                    StatusPill(text: library.label, systemImage: "cpu", color: library.tint)
                    Text(sharedModel.anisetteServerURL)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }

                if AnisetteServers.library(of: sharedModel.anisetteServerURL) == .android {
                    CalloutCard(tint: .orange) {
                        Text("Apple refuses sign-ins through Android ADI servers (-80046). Pick a Mac ADI server.".loc)
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Button {
                    showServerTester = true
                } label: {
                    Label("Test Servers".loc, systemImage: "speedometer")
                }
                .buttonStyle(SecondaryButtonStyle())

                Button {
                    clientInfoText = sharedModel.customClientInfo
                    showClientInfoAlert = true
                } label: {
                    HStack(spacing: 8) {
                        Text("Client Info".loc)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text(sharedModel.customClientInfo.isEmpty ? "Automatic".loc : sharedModel.customClientInfo)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "pencil")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .fieldBackground()
                }
                .buttonStyle(.plain)

                Text("Recommended: any Mac ADI server. If yours doesn't answer, sign-in tries the next one by itself. Each kind of server keeps its own identity.".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var troubleshootingCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "Troubleshooting".loc, systemImage: "wrench.and.screwdriver.fill")

                NavigationLink {
                    LogsView()
                } label: {
                    HStack(spacing: 12) {
                        IconBadge(systemImage: "doc.text.magnifyingglass")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Logs".loc)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("View and share what happened (personal data redacted)".loc)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    if sharedModel.isLogin { confirmResetIdentity = true } else { resetIdentity() }
                } label: {
                    Label("Reset Anisette Identity".loc, systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(SecondaryButtonStyle(tint: .orange))

                Button(role: .destructive) {
                    confirmCleanUp = true
                } label: {
                    Label("Clean Up Keychain".loc, systemImage: "trash")
                }
                .buttonStyle(SecondaryButtonStyle(tint: .red))

                Text("Errors -45061, -22410 or “adi_pb too large”: reset the anisette identity. Anything else that keeps failing: clean up the keychain, reopen the app and sign in once.".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("If you use SideStore and are already signed in, you can also export your SideStore account from its settings and import it here.".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Source & reminders

    static let sourceURL = "https://raw.githubusercontent.com/6itoon/ram-6itoon/main/source.json"

    private func openSource(scheme: String) {
        let encoded = Self.sourceURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? Self.sourceURL
        guard let url = URL(string: "\(scheme)://source?url=\(encoded)") else { return }
        openURL(url) { accepted in
            if !accepted {
                UIPasteboard.general.string = Self.sourceURL
                showToast("App not installed — source link copied".loc)
            }
        }
    }

    private var sourceCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "Updates".loc, systemImage: "arrow.down.app.fill")
                Text("Add the ram 6itoon source to SideStore or AltStore and new versions arrive there by themselves.".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button {
                        openSource(scheme: "sidestore")
                    } label: {
                        Label("SideStore", systemImage: "plus.app")
                    }
                    .buttonStyle(SecondaryButtonStyle())

                    Button {
                        openSource(scheme: "altstore")
                    } label: {
                        Label("AltStore", systemImage: "plus.app")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }

                Button {
                    UIPasteboard.general.string = Self.sourceURL
                    Haptics.tap()
                    showToast("Source link copied".loc)
                } label: {
                    HStack(spacing: 8) {
                        Text(Self.sourceURL)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Image(systemName: "doc.on.doc")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.accent2)
                    }
                    .fieldBackground()
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var remindersCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "Reminders".loc, systemImage: "bell.badge.fill")
                Toggle(isOn: Binding(
                    get: { sharedModel.expiryReminders },
                    set: { newValue in Task { await setReminders(newValue) } }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Expiry reminders".loc)
                            .font(.subheadline.weight(.semibold))
                        Text("A notification a day before App IDs expire, so you can refresh your apps in time.".loc)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(Theme.accent2)
            }
        }
    }

    private func setReminders(_ on: Bool) async {
        if on {
            guard await ExpiryReminders.requestPermission() else {
                sharedModel.expiryReminders = false
                presentError("Notifications are off for ram 6itoon. Turn them on in iOS Settings › Notifications.".loc)
                return
            }
            sharedModel.expiryReminders = true
            await ExpiryReminders.reschedule()
            Haptics.success()
            showToast("Reminders on".loc)
        } else {
            sharedModel.expiryReminders = false
            ExpiryReminders.cancelAll()
            showToast("Reminders off".loc)
        }
    }

    private var creditsCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle(title: "Credits".loc, systemImage: "heart.fill")
                LinkRow(systemImage: "memorychip.fill",
                        title: "GetMoreRam",
                        detail: "Original project by hugeBlack".loc,
                        url: "https://github.com/hugeBlack/GetMoreRam")
                LinkRow(systemImage: "paintbrush.fill",
                        title: "SideInstaller",
                        detail: "By FrizzleM: the design, and the model for installing apps".loc,
                        url: "https://github.com/FrizzleM/SideInstaller")
                LinkRow(systemImage: "chevron.left.forwardslash.chevron.right",
                        title: "ram-6itoon",
                        detail: "Source code".loc,
                        url: "https://github.com/6itoon/ram-6itoon")
                NavigationLink {
                    LicensesView()
                } label: {
                    HStack(spacing: 12) {
                        IconBadge(systemImage: "doc.text.fill")
                        Text("Licenses".loc)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Sheets

    var loginModal: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    PanelCard {
                        VStack(alignment: .leading, spacing: 16) {
                            SectionTitle(title: "Sign in".loc, systemImage: "person.crop.circle.fill")

                            fieldLabel("Apple ID".loc)
                            TextField("name@example.com", text: $viewModel.appleID)
                                .keyboardType(.emailAddress)
                                .textContentType(.username)
                                .textInputAutocapitalization(.never)
                                .disableAutocorrection(true)
                                .disabled(viewModel.isLoginInProgress)
                                .fieldBackground()

                            fieldLabel("Password".loc)
                            SecureField("••••••••", text: $viewModel.password)
                                .textContentType(.password)
                                // Latin keys: an Apple password has no Persian letters or digits.
                                .keyboardType(.asciiCapable)
                                .disabled(viewModel.isLoginInProgress)
                                .fieldBackground()

                            if viewModel.needVerificationCode {
                                fieldLabel("Verification Code".loc)
                                TextField("000000", text: $viewModel.verificationCode)
                                    .keyboardType(.numberPad)
                                    .textContentType(.oneTimeCode)
                                    .font(.title3.monospacedDigit())
                                    .disabled(viewModel.isVerificationCodeSubmitting)
                                    .fieldBackground()
                                Text("Enter the 6-digit code shown on your trusted Apple device or sent by SMS.".loc)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Button {
                        Task{ await loginButtonClicked() }
                    } label: {
                        HStack(spacing: 10) {
                            if viewModel.isVerificationCodeSubmitting || (viewModel.isLoginInProgress && !viewModel.needVerificationCode) {
                                ProgressView().tint(.white)
                            }
                            Text(viewModel.needVerificationCode ? "Verify".loc : "Continue".loc)
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(continueButtonDisabled)

                    if !viewModel.progress.isEmpty {
                        CalloutCard(tint: Theme.accent2) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(viewModel.progress)
                                    .font(.subheadline.weight(.semibold))
                                Text("This can take a few minutes the first time. Keep the app open; later sign-ins are quick.".loc)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if !viewModel.logs.isEmpty {
                        PanelCard {
                            VStack(alignment: .leading, spacing: 12) {
                                SectionTitle(title: "Debugging".loc, systemImage: "terminal.fill")
                                Text(viewModel.logs)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .padding(20)
            }
            .background(AppBackground())
            .navigationTitle("Sign in".loc)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel".loc, role: .cancel) {
                        viewModel.cancelAuthentication()
                        viewModel.loginModalShow = false
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .onAppear {
            viewModel.loadSavedCredentials()
        }
        .interactiveDismissDisabled(viewModel.isLoginInProgress)
        // On the sheet itself: an alert on the screen behind it can't appear.
        .alert("Error".loc, isPresented: $loginErrorShow) {
            Button("OK".loc, action: {})
        } message: {
            Text(loginErrorInfo)
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    var teamSelectionView: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    PanelCard {
                        VStack(alignment: .leading, spacing: 0) {
                            SectionTitle(title: "Choose Team".loc, systemImage: "person.3.fill")
                                .padding(.bottom, 14)
                            ForEach(Array(viewModel.availableTeams.enumerated()), id: \.offset) { index, team in
                                if index > 0 {
                                    Divider().overlay(Color.white.opacity(0.08))
                                }
                                Button {
                                    selectTeam(team)
                                } label: {
                                    HStack(spacing: 12) {
                                        IconBadge(systemImage: "person.3.fill")
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(team.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Text("\(team.identifier) · \(teamTypeDescription(team.type))")
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 8)
                                        Image(systemName: "chevron.forward")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.vertical, 10)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(20)
            }
            .background(AppBackground())
            .navigationTitle("Choose Team".loc)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel".loc, role: .cancel) {
                        cancelTeamSelection()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
    }

    func loginButtonClicked() async {
        do {
            if viewModel.needVerificationCode {
                viewModel.submitVerificationCode()
                return
            }

            guard try await viewModel.authenticate() else { return }
            if viewModel.availableTeams.count == 1, let team = viewModel.availableTeams.first {
                selectTeam(team)
            } else {
                chooseTeamAfterLogin = true
            }
            viewModel.loginModalShow = false
        } catch is CancellationError {
            return
        } catch {
            Haptics.error()
            if viewModel.loginModalShow {
                loginErrorInfo = error.detailedDescription
                loginErrorShow = true
            } else {
                presentError(error.detailedDescription)
            }
        }
    }

    /// Shows an error once the dialog or picker that led to it has closed; an
    /// alert asked for while another is closing is dropped.
    private func presentError(_ text: String) {
        errorInfo = text
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            errorShow = true
        }
    }

    private func changeServer(_ url: String) {
        guard AnisetteServers.normalized(url) != AnisetteServers.normalized(sharedModel.anisetteServerURL) else { return }
        if sharedModel.changingServerSignsOut(url) {
            // The menu or alert this came from is still closing.
            Task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                pendingServerURL = url
            }
        } else {
            applyServer(url)
        }
    }

    private func applyServer(_ url: String) {
        let signedOut = sharedModel.applyAnisetteServer(url)
        Haptics.tap()
        showToast(signedOut ? "Server changed — sign in again".loc : "Server changed".loc)
    }

    private func resetIdentity() {
        AnisetteDataHelper.shared.resetADI()
        sharedModel.signOut()
        Haptics.success()
        showToast("Anisette identity reset".loc)
    }

    private func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if toast == text { toast = nil }
        }
    }

    func signOut() {
        sharedModel.signOut()
        viewModel.availableTeams = []
        Haptics.tap()
        showToast("Signed out".loc)
    }

    private var continueButtonDisabled: Bool {
        if viewModel.needVerificationCode {
            return viewModel.isVerificationCodeSubmitting ||
                viewModel.normalizedVerificationCode.count < 6
        }
        return viewModel.isLoginInProgress
    }
    
    func cleanUp() {
        AnisetteDataHelper.shared.abandonCurrentRequest()
        Keychain.shared.removeAllIdentities()
        Keychain.shared.appleIDPassword = nil
        Keychain.shared.appleIDEmailAddress = nil
        AnisetteDataHelper.shared.resetClientInfo()
        sharedModel.signOut()
        ExpiryReminders.forget()
        viewModel.reloadSavedAppleID()
        viewModel.appleID = ""
        viewModel.password = ""
        Haptics.success()
        showToast("Keychain cleaned".loc)
        viewModel.availableTeams = []
        viewModel.teamSelectionShow = false
    }
    
    func importSideStoreAccount(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else {
                throw "No file selected.".loc
            }
            
            let didStartAccessing = url.startAccessingSecurityScopedResource()
            defer {
                if didStartAccessing {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            
            let data = try Data(contentsOf: url)
            let account = try SideStoreAccountImporter.importAccount(from: data)
            
            viewModel.appleID = account.email
            viewModel.password = account.password
            viewModel.reloadSavedAppleID()
            sharedModel.signOut()
            viewModel.availableTeams = []
            viewModel.teamSelectionShow = false
            importResultInfo = "Imported %@.\nTap “Sign in” to continue.".localizeWithFormat(account.email)
            Task {
                // The file picker is still closing.
                try? await Task.sleep(nanoseconds: 600_000_000)
                importResultShow = true
            }
        } catch {
            presentError(error.detailedDescription)
        }
    }
    
    func selectTeam(_ team: Team) {
        Haptics.success()
        sharedModel.team = team
        sharedModel.isLogin = true
        viewModel.availableTeams = []
        viewModel.teamSelectionShow = false
    }
    
    func cancelTeamSelection() {
        viewModel.availableTeams = []
        viewModel.teamSelectionShow = false
        sharedModel.signOut()
    }
    
    func teamTypeDescription(_ type: TeamType) -> String {
        switch type {
        case .free:
            return "Free".loc
        case .individual:
            return "Individual".loc
        case .organization:
            return "Organization".loc
        case .unknown:
            return "Unknown".loc
        }
    }
}
