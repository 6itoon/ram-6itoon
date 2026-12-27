//
//  SetupView.swift
//  ram 6itoon
//
//  Help with the pairing file, the connection and the certificate.
//

import InstallKit
import StosSign_API
import StosSign_Common
import SwiftUI
import UIKit

enum SetupPage: String, Identifiable {
    case pairing, connection, certificate
    var id: String { rawValue }
}

struct SetupView: View {
    var page: SetupPage
    @ObservedObject private var center = InstallCenter.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @StateObject private var selfPairing = SelfPairing()
    @State private var importing = false
    @State private var message: String?
    @State private var testing = false
    @State private var testResult: (ok: Bool, text: String)?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    switch page {
                    case .pairing: pairing
                    case .connection: connection
                    case .certificate: CertificateSetup()
                    }
                    if let message {
                        CalloutCard(tint: .orange) {
                            Text(message).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(20)
            }
            .background(AppBackground())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done".loc) { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .documentPicker(isPresented: $importing) { importPairing($0) }
        .onDisappear { selfPairing.cancel() }
        .interactiveDismissDisabled(selfPairing.isRunning)
        .onChange(of: center.notice) { _, notice in
            // Shown here while this page covers the one that usually does.
            guard let notice else { return }
            // Good news shows by itself, as the green card.
            message = center.noticeIsGood ? nil : notice
            center.notice = nil
        }
    }

    private var title: String {
        switch page {
        case .pairing: return "Pairing".loc
        case .connection: return "Connection".loc
        case .certificate: return "Certificate".loc
        }
    }

    // MARK: Pairing

    @ViewBuilder private var pairing: some View {
        if !center.pairing.isEmpty {
            CalloutCard(tint: .green) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("This iPhone is paired with the app.".loc, systemImage: "checkmark.seal.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.green)
                    Text(center.pairing.contains(.lockdown)
                         ? "It connects straight to this iPhone on Wi-Fi; no VPN needed.".loc
                         : "It connects through the loopback VPN, the one SideStore uses.".loc)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if SelfPairing.isSupported { selfPairingCard }
        PanelCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "From SideStore".loc, systemImage: "arrow.left.arrow.right")
                Text("SideStore opens, hands over its pairing file and brings you back here. It needs a SideStore version from September 2026 or later.".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    ask(center.askSideStoreForPairing())
                } label: {
                    Label("Get It from SideStore".loc, systemImage: "arrow.down.doc.fill")
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
        PanelCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "From a file".loc, systemImage: "folder.fill")
                Text("Any pairing file made for this iPhone works, for example one from iLoader or idevice_pair. On iOS 26.4 and later one with both kinds of records is best.".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    importing = true
                } label: {
                    Label("Choose a Pairing File".loc, systemImage: "doc.badge.plus")
                }
                .buttonStyle(SecondaryButtonStyle())
                if !center.pairing.isEmpty {
                    Button(role: .destructive) {
                        center.removePairing()
                    } label: {
                        Label("Remove Pairing File".loc, systemImage: "trash")
                    }
                    .buttonStyle(SecondaryButtonStyle(tint: .red))
                }
            }
        }
    }

    private var selfPairingCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "Pair this iPhone".loc, systemImage: "iphone.radiowaves.left.and.right")
                Text("No computer and no file. Stay on Wi-Fi.".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                switch selfPairing.state {
                case .code(let code):
                    VStack(spacing: 6) {
                        Text(verbatim: code)
                            .font(.system(size: 40, weight: .bold, design: .monospaced))
                            .kerning(6)
                            .textSelection(.enabled)
                            .environment(\.layoutDirection, .leftToRight)
                        Text("Type this code into Settings.".loc).font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                default:
                    step(1, "Tap Start, and allow the local network and notifications.".loc)
                    step(2, "In Settings open Privacy & Security › Developer Mode and scroll to the bottom.".loc)
                    step(3, "Tap “Pair with ram 6itoon”. The code comes as a notification; type it in, then come back.".loc)
                }
                if case .failed(let reason) = selfPairing.state {
                    Label(reason, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if selfPairing.isRunning && selfPairing.isHidden {
                    Label("iOS doesn't let the app be seen. Allow it under Settings › Privacy & Security › Local Network.".loc, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if selfPairing.isRunning {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Waiting for Settings…".loc).font(.subheadline)
                        Spacer(minLength: 8)
                        Button("Cancel".loc) { selfPairing.cancel() }
                            .font(.subheadline.weight(.semibold))
                    }
                    Button {
                        openURL(URL(string: "App-prefs:")!) { accepted in
                            if !accepted { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                        }
                    } label: {
                        Label("Open Settings".loc, systemImage: "gear")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                } else {
                    Button {
                        message = nil
                        selfPairing.start()
                    } label: {
                        Label(center.pairing.isEmpty ? "Start Pairing".loc : "Pair Again".loc, systemImage: "link")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
            }
        }
        .animation(.smooth, value: selfPairing.state)
    }

    private func ask(_ url: URL?) {
        guard let url else { return }
        openURL(url) { accepted in
            if !accepted { message = "SideStore isn't installed on this iPhone.".loc }
        }
    }

    private func importPairing(_ url: URL) {
        do {
            defer { try? FileManager.default.removeItem(at: url) }
            try center.setPairing(Data(contentsOf: url))
            message = nil
            Haptics.success()
        } catch {
            message = error.localizedDescription
            Haptics.error()
        }
    }

    // MARK: Connection

    @ViewBuilder private var connection: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "Right now".loc, systemImage: "dot.radiowaves.left.and.right")
                fact("Wi-Fi or Personal Hotspot".loc, center.network.own.first)
                fact("Loopback VPN".loc, center.network.vpn)
                Button {
                    test()
                } label: {
                    HStack(spacing: 10) {
                        if testing { ProgressView().tint(.white) } else { Image(systemName: "bolt.horizontal.fill") }
                        Text(testing ? "Connecting…".loc : "Test the Connection".loc)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(testing || center.pairing.isEmpty)
                if let testResult {
                    Label(testResult.text, systemImage: testResult.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(testResult.ok ? .green : .orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        PanelCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "Loopback VPN".loc, systemImage: "arrow.triangle.capsulepath")
                Text("A VPN that never leaves the iPhone: it hands this app's connections back to the iPhone, so it takes them as a computer's. If you already have one for SideStore, just turn it on. Otherwise:".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                step(1, "Get WireGuard, free on the App Store.".loc)
                Link(destination: URL(string: "https://apps.apple.com/app/id1441195209")!) {
                    Label("Open the App Store".loc, systemImage: "arrow.up.right.square")
                }
                .buttonStyle(SecondaryButtonStyle())
                step(2, "Share this file to WireGuard and allow the VPN.".loc)
                if let file = Self.configurationFile {
                    ShareLink(item: file) {
                        Label("Share Loopback.conf".loc, systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
                step(3, "Turn it on in WireGuard and come back. It works while this app is open and on Wi-Fi.".loc)
            }
        }
    }

    private static let configurationFile: URL? = {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Loopback.conf")
        return (try? Data(Loopback.configuration.utf8).write(to: file)) == nil ? nil : file
    }()

    private func fact(_ title: String, _ value: String?) -> some View {
        HStack(spacing: 12) {
            IconBadge(systemImage: value == nil ? "minus" : "checkmark", tint: value == nil ? .gray : .green)
            Text(title).font(.subheadline.weight(.semibold))
            Spacer(minLength: 8)
            Text(value ?? "Off".loc)
                .font(value == nil ? .caption : .caption.monospaced())
                .foregroundStyle(.secondary)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(number, format: .number)
                .font(.caption.weight(.bold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Theme.accent.opacity(0.3)))
            Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func test() {
        testing = true
        testResult = nil
        Task {
            do {
                let link = try await center.connect()
                let route = link.info.route == "direct" ? "Connected directly, without a VPN.".loc : "Connected through the loopback VPN.".loc
                testResult = (true, [route, link.info.version.map { "iOS \($0)" }].compactMap { $0 }.joined(separator: " "))
                Haptics.success()
            } catch {
                testResult = (false, InstallProblem(error).errorDescription ?? "")
                Haptics.error()
            }
            testing = false
        }
    }
}

// MARK: - Certificate

private struct CertificateSetup: View {
    @EnvironmentObject private var sharedModel: SharedModel
    @ObservedObject private var center = InstallCenter.shared
    @Environment(\.openURL) private var openURL

    @State private var listed: [PortalCertificate]?
    @State private var working = false
    @State private var error: String?
    @State private var revoking: PortalCertificate?

    private var identity: SigningIdentity? {
        sharedModel.team.flatMap { center.identity(for: $0.identifier) }
    }

    var body: some View {
        if let identity {
            CalloutCard(tint: .green) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("This app has a certificate.".loc, systemImage: "checkmark.seal.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.green)
                    Text(identity.name).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        PanelCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "Use SideStore's".loc, systemImage: "arrow.left.arrow.right")
                Text("The best way when you have SideStore: both apps sign with one certificate and nothing stops working. SideStore asks before it hands it over.".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    guard let url = center.askSideStoreForCertificate() else { return }
                    openURL(url) { accepted in
                        if !accepted { error = "SideStore isn't installed on this iPhone.".loc }
                    }
                } label: {
                    Label("Get It from SideStore".loc, systemImage: "checkmark.seal")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        PanelCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "At Apple".loc, systemImage: "building.columns.fill")
                if let listed {
                    if listed.isEmpty {
                        Text("Your team has no certificate. This app makes one when it installs something.".loc)
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(listed) { certificate in
                        HStack(spacing: 12) {
                            IconBadge(systemImage: "seal.fill")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(certificate.machineName ?? certificate.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(isOurs(certificate) ? "Used by this app".loc : "Made by another app or computer".loc)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Button("Revoke".loc, role: .destructive) { revoking = certificate }
                                .font(.caption.weight(.bold))
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .tint(.red)
                                .disabled(working)
                        }
                    }
                }
                Button {
                    load()
                } label: {
                    HStack(spacing: 10) {
                        if working { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                        Text("Show Certificates".loc)
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(working || sharedModel.session == nil)
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .confirmationDialog("Revoke this certificate?".loc,
                            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
                            titleVisibility: .visible, presenting: revoking) { certificate in
            Button("Revoke".loc, role: .destructive) { revoke(certificate) }
            Button("Cancel".loc, role: .cancel) {}
        } message: { _ in
            Text("Every app signed with it stops opening, SideStore and this app included, until it's signed and installed again. This can't be undone.".loc)
        }
    }

    private func isOurs(_ certificate: PortalCertificate) -> Bool {
        identity?.serial == SigningIdentity.normalized(serial: certificate.serial)
    }

    private func perform(_ work: @escaping (Team, AppleAPISession) async throws -> Void) {
        guard let team = sharedModel.team, let session = sharedModel.session else { return }
        working = true
        error = nil
        Task {
            do {
                await sharedModel.refreshAnisette()
                try await work(team, session)
                listed = try await PortalAPI.certificates(team: team, session: session)
            } catch {
                self.error = error.localizedDescription
                Haptics.error()
            }
            working = false
        }
    }

    private func load() { perform { _, _ in } }

    private func revoke(_ certificate: PortalCertificate) {
        let ours = isOurs(certificate)
        perform { team, session in
            try await PortalAPI.revokeCertificate(certificate, team: team, session: session)
            LogStore.shared.append("Certificate revoked on request")
            if ours { center.setIdentity(nil, for: team.identifier) }
        }
    }
}
