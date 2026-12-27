//
//  InstallJob.swift
//  ram 6itoon
//
//  One app on its way to the home screen.
//

import Foundation
import InstallKit
import StosSign_API
import StosSign_Common
import SwiftUI
import UIKit

/// Something that stops an install, with what to do about it.
struct InstallProblem: LocalizedError {
    enum Fix { case none, signIn, pairing, vpn, wifi, certificate }

    var title: String
    var advice: String
    var fix: Fix = .none
    /// Technical, for the curious and for reports.
    var detail: String?

    var errorDescription: String? { advice.isEmpty ? title : "\(title)\n\(advice)" }

    static var signedOut: InstallProblem {
        InstallProblem(title: "Sign in first".loc,
                       advice: "Apps are signed with your Apple ID. Sign in on the Settings tab, then come back.".loc,
                       fix: .signIn)
    }

    static var noPairing: InstallProblem {
        InstallProblem(title: "This iPhone isn't paired yet".loc,
                       advice: "Pairing lets the app talk to the iPhone it runs on. It takes a minute, once.".loc,
                       fix: .pairing)
    }

    static var certificateTaken: InstallProblem {
        InstallProblem(title: "Your Apple ID already has a certificate".loc,
                       advice: "Apple gives a free account only one or two. Use SideStore's, so both apps keep working.".loc,
                       fix: .certificate)
    }

    init(title: String, advice: String, fix: Fix = .none, detail: String? = nil) {
        self.title = title
        self.advice = advice
        self.fix = fix
        self.detail = detail
    }

    /// A connection that didn't come up.
    init(connecting error: EngineError) {
        detail = error.message
        LogStore.shared.append("Connecting failed [\(error.code)]: \(error.message)")
        switch error.code {
        case "vpn_off":
            title = "The loopback VPN is off".loc
            advice = "Your pairing file connects only through it. Turn it on in WireGuard, LocalDevVPN or wherever you use it for SideStore, and stay on Wi-Fi.".loc
            fix = .vpn
        case "no_wifi":
            title = "No Wi-Fi".loc
            advice = "Join a Wi-Fi network or turn on Personal Hotspot. Mobile data alone isn't enough.".loc
            fix = .wifi
        case "no_listener":
            title = "iOS isn't taking connections".loc
            advice = "Turn on Developer Mode in Settings › Privacy & Security. If it's on already, restart the iPhone and try again.".loc
        case "pairing_rejected":
            title = "The iPhone doesn't accept this pairing file".loc
            advice = "It was made for another iPhone, or pairing was reset since. Get a new one.".loc
            fix = .pairing
        case "bad_pairing":
            title = "The pairing file can't be read".loc
            advice = "Get a new one from SideStore or a computer.".loc
            fix = .pairing
        default:
            title = "Couldn't connect to this iPhone".loc
            advice = "Check that Wi-Fi is on and the loopback VPN is connected, then try again.".loc
            fix = .vpn
        }
    }

    init(_ error: Error) {
        switch error {
        case let problem as InstallProblem:
            self = problem
        case let error as PackageError:
            self.init(package: error)
        case let error as EngineError:
            self.init(engine: error)
        default:
            self.init(title: "It didn't work".loc, advice: error.localizedDescription,
                      detail: error is String ? nil : error.detailedDescription)
        }
    }

    private init(package error: PackageError) {
        switch error {
        case .notAnApp:
            self.init(title: "There's no app in this file.".loc, advice: "Pick another .ipa file.".loc)
        case .encrypted:
            self.init(title: "This app is encrypted".loc,
                      advice: "It comes straight from the App Store and would never open. Look for a decrypted .ipa.".loc)
        case .unpack, .pack:
            self.init(title: "The app couldn't be unpacked".loc,
                      advice: "The file may be damaged, or the iPhone is out of space. Unpacking takes about three times the app's size.".loc)
        case .sign(let message):
            self.init(title: "Signing failed".loc, advice: message)
        }
    }

    private init(engine error: EngineError) {
        let text = error.message.lowercased()
        // installd's own names for what it objects to.
        if text.contains("applicationverificationfailed") || text.contains("0xe8008") {
            self.init(title: "iOS didn't accept the signature".loc,
                      advice: "Turn on Developer Mode in Settings › Privacy & Security, and check that the certificate wasn't revoked. Then try again.".loc,
                      detail: error.message)
        } else if text.contains("maximum number of") || text.contains("maximum app") || text.contains("0xe8008024") {
            self.init(title: "Three apps are the limit".loc,
                      advice: "With a free Apple ID iOS runs three sideloaded apps at a time. Remove one and try again.".loc,
                      detail: error.message)
        } else if text.contains("deviceosversiontoolow") || text.contains("minimumosversion") {
            self.init(title: "This app needs a newer iOS".loc, advice: "Look for an older version of the app.".loc,
                      detail: error.message)
        } else if text.contains("space") {
            self.init(title: "Not enough space".loc, advice: "Free up some space on the iPhone and try again.".loc,
                      detail: error.message)
        } else {
            self.init(title: "iOS couldn't install the app".loc,
                      advice: "Keep this app open and Wi-Fi on while it installs, then try again.".loc, detail: error.message)
        }
    }
}

@MainActor
final class InstallJob: ObservableObject, Identifiable {
    enum Stage: Int, CaseIterable {
        case download, connect, certificate, appIDs, profiles, sign, upload, install

        var title: String {
            switch self {
            case .download: return "Downloading".loc
            case .connect: return "Connecting to this iPhone".loc
            case .certificate: return "Getting the certificate".loc
            case .appIDs: return "Preparing the App ID".loc
            case .profiles: return "Getting the profile".loc
            case .sign: return "Signing".loc
            case .upload: return "Copying to the iPhone".loc
            case .install: return "Installing".loc
            }
        }
    }

    enum State: Equatable { case ready, running, failed, done }

    let id = UUID()
    /// Finds the link, for apps whose newest file has a name of its own.
    private let find: (() async throws -> URL)?
    private var link: URL?
    let iconURL: URL?
    private var file: URL?
    @Published private(set) var info: PackageInfo?
    @Published private(set) var name: String
    @Published private(set) var icon: UIImage?

    @Published private(set) var state: State = .ready
    @Published private(set) var stage: Stage = .download
    /// Within the stage, where it can be told.
    @Published private(set) var fraction: Double?
    @Published private(set) var problem: InstallProblem?
    /// What was left out without stopping the install.
    @Published private(set) var warnings: [String] = []

    // Options, remembered for the next app
    @Published var addsMemory = UserDefaults.standard.object(forKey: "InstallAddMemory") as? Bool ?? true {
        didSet { UserDefaults.standard.set(addsMemory, forKey: "InstallAddMemory") }
    }
    @Published var keepsExtensions = UserDefaults.standard.bool(forKey: "InstallKeepExtensions") {
        didSet { UserDefaults.standard.set(keepsExtensions, forKey: "InstallKeepExtensions") }
    }

    private var task: Task<Void, Never>?

    var isRunning: Bool { state == .running }
    var hasDownload: Bool { link != nil || find != nil }
    var host: String? { link?.host }

    init(link: URL, name: String, iconURL: URL?) {
        find = nil
        self.link = link
        self.name = name
        self.iconURL = iconURL
    }

    init(_ app: CatalogApp, channel: CatalogApp.Channel) {
        find = { try await app.download(channel) }
        iconURL = nil
        name = app.name
        icon = CatalogIcons.shared.images[app]
    }

    init(file: URL, info: PackageInfo) {
        find = nil
        link = nil
        iconURL = nil
        self.file = file
        name = info.name
        take(info)
    }

    deinit {
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    private func take(_ info: PackageInfo) {
        self.info = info
        name = info.name
        if let data = info.icon { icon = UIImage(data: data) }
    }

    // MARK: Running

    func start() {
        guard state != .running, state != .done else { return }
        state = .running
        problem = nil
        warnings = []
        fraction = nil
        UIApplication.shared.isIdleTimerDisabled = true
        // Going to turn on the VPN, or to another app, shouldn't end it.
        let presence = BackgroundPresence()
        presence.begin()
        task = Task { [weak self] in
            await self?.work()
            UIApplication.shared.isIdleTimerDisabled = false
            presence.end()
            if UIApplication.shared.applicationState == .background { InstallCenter.shared.wentAway() }
        }
    }

    /// Works until the app is on its way over; that can't be stopped halfway.
    func cancel() { task?.cancel() }

    var canCancel: Bool { isRunning && stage.rawValue < Stage.upload.rawValue }

    private func enter(_ stage: Stage) throws {
        try Task.checkCancellation()
        LogStore.shared.append("Install: \(stage)")
        withAnimation(.smooth) {
            self.stage = stage
            fraction = nil
        }
    }

    private func work() async {
        do {
            try await install()
            state = .done
            LogStore.shared.append("Installed \(name)")
            Haptics.success()
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                state = .ready
                return
            }
            let problem = InstallProblem(error)
            LogStore.shared.append("Install failed at \(stage): \(problem.title) \(problem.detail ?? problem.advice)")
            self.problem = problem
            state = .failed
            Haptics.error()
        }
    }

    private func install() async throws {
        let model = DataManager.shared.model
        guard let session = model.session, let team = model.team else { throw InstallProblem.signedOut }
        let center = InstallCenter.shared
        guard !center.pairing.isEmpty else { throw InstallProblem.noPairing }

        // Everything that can fail for free comes before anything that uses up
        // one of the week's App IDs, and nobody should wait for a download to
        // learn that the VPN is off.
        if !center.canConnect {
            try enter(.connect)
            _ = try await center.connect()
        }
        let file = try await package()
        try enter(.connect)
        let udid = try await center.connect().info.udid
        guard let udid else {
            throw InstallProblem(title: "Couldn't connect to this iPhone".loc, advice: "", detail: "no UDID")
        }

        try enter(.certificate)
        await model.refreshAnisette()
        try await PortalAPI.registerDevice(udid: udid, name: UIDevice.current.name, team: team, session: session)
        let identity = try await Provisioning.identity(team: team, session: session)

        try enter(.appIDs)
        let keepsExtensions = keepsExtensions
        let package = try await Task.detached(priority: .userInitiated) { () -> AppPackage in
            let package = try AppPackage(ipa: file)
            try package.prepare(teamID: team.identifier, keepExtensions: keepsExtensions)
            return package
        }.value
        let appIDs = try await registerAppIDs(for: package, team: team, session: session)

        try enter(.profiles)
        var profiles: [String: Data] = [:]
        var expires: Date?
        for (index, component) in package.components.enumerated() {
            try Task.checkCancellation()
            guard let appID = appIDs[component.bundleID] else { continue }
            await model.refreshAnisette()
            let profile = try await Provisioning.freshProfile(for: appID, identity: identity, udid: udid,
                                                              team: team, session: session)
            profiles[component.bundleID] = profile.data
            if let date = profile.expires { expires = min(expires ?? date, date) }
            fraction = Double(index + 1) / Double(package.components.count)
        }
        checkMemory(in: profiles[package.main.bundleID])

        try enter(.sign)
        let signed = try await Task.detached(priority: .userInitiated) { [profiles] in
            try package.sign(with: identity, profiles: profiles)
        }.value

        try enter(.upload)
        let bundleID = package.main.bundleID
        // A new tunnel: the first has been idle while Apple was asked.
        let device = try await center.connect()
        try await device.install(ipa: signed, bundleID: bundleID) { [weak self] step, fraction in
            Task { @MainActor [weak self] in
                guard let self, self.state == .running else { return }
                let stage: Stage = step == .upload ? .upload : .install
                if stage != self.stage { withAnimation(.smooth) { self.stage = stage } }
                self.fraction = fraction
            }
        }
        withExtendedLifetime(package) {}
        await handPairing(to: bundleID, over: device)

        center.remember(InstalledRecord(id: bundleID, name: name, version: info?.version ?? "",
                                        teamID: team.identifier, components: package.components.map(\.bundleID),
                                        expires: expires, installed: Date(), hasIcon: false,
                                        serial: identity.serial), icon: icon)
        if let own = self.file {
            try? FileManager.default.removeItem(at: own)
            self.file = nil
        }
    }

    // MARK: Steps

    /// SideStore can start working right away when it finds a pairing file.
    private func handPairing(to bundleID: String, over device: DeviceLink) async {
        guard let file = InstallCenter.shared.pairingFile, let original = info?.bundleID,
              ["com.SideStore.SideStore", "com.sidestore.sidestore"].contains(original) else { return }
        do {
            try await device.place(file, named: "ALTPairingFile.mobiledevicepairing", inDocumentsOf: bundleID)
            LogStore.shared.append("SideStore has the pairing file")
        } catch {
            warn("The pairing file couldn't be put into SideStore. Import it there yourself.".loc, error)
        }
    }

    private func package() async throws -> URL {
        if let file, FileManager.default.fileExists(atPath: file.path) { return file }
        try enter(.download)
        if link == nil, let find { link = try await find() }
        guard let link else { throw PackageError.notAnApp }
        let target = InstallCenter.newPackageFile()
        do {
            try await Downloader.download(link, to: target) { [weak self] fraction in
                Task { @MainActor [weak self] in self?.fraction = fraction }
            }
            take(try await Task.detached { try PackageInfo(ipa: target) }.value)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        file = target
        return target
    }

    private func registerAppIDs(for package: AppPackage, team: Team, session: AppleAPISession) async throws -> [String: AppID] {
        let model = DataManager.shared.model
        await model.refreshAnisette()
        let listing = try await PortalAPI.listAppIDs(team: team, session: session)
        let missing = package.components.filter { component in
            !listing.items.contains { $0.appID.bundleIdentifier == component.bundleID }
        }
        if let left = listing.availableQuantity, left < missing.count {
            throw InstallProblem(title: "No App IDs left this week".loc,
                                 advice: "This app needs %1$d and you have %2$d. They come back seven days after they were made; leaving out the app's extensions helps too.".localizeWithFormat(missing.count, left))
        }
        var result: [String: AppID] = [:]
        for (index, component) in package.components.enumerated() {
            try Task.checkCancellation()
            await model.refreshAnisette()
            let known = listing.items.first { $0.appID.bundleIdentifier == component.bundleID }
            let appID: AppID
            if let known {
                appID = known.appID
            } else {
                appID = try await PortalAPI.addAppID(name: component.name, bundleID: component.bundleID,
                                                     team: team, session: session)
            }
            result[component.bundleID] = appID
            if addsMemory && !component.isExtension {
                for capability in model.selectedCapabilities where known?.enabledFeatures.contains(capability) != true {
                    do {
                        try await PortalAPI.enable(capability, on: appID, team: team, session: session)
                        model.markEnabled(appID.identifier, capability: capability)
                    } catch {
                        warn("%@ couldn't be added.".localizeWithFormat(Capability.named(capability)?.localizedName ?? capability), error)
                    }
                }
            }
            if !component.groups.isEmpty {
                do {
                    try await PortalAPI.enable("APP_GROUPS", on: appID, team: team, session: session)
                    let groups = component.groups.map { AppPackage.identifier($0, for: team.identifier) }
                    try await PortalAPI.assign(groups: groups, to: appID, team: team, session: session)
                } catch {
                    warn("App groups couldn't be set up, so widgets and extensions may not see the app's data.".loc, error)
                }
            }
            fraction = Double(index + 1) / Double(package.components.count)
        }
        return result
    }

    private func warn(_ text: String, _ error: Error) {
        LogStore.shared.append("\(text) \(error.localizedDescription)")
        if !warnings.contains(text) { warnings.append(text) }
    }

    /// The profile says what the app really gets.
    private func checkMemory(in profile: Data?) {
        guard addsMemory, warnings.isEmpty, let profile, let contents = ProfileContents(profile),
              DataManager.shared.model.selectedCapabilities.contains(Capability.increasedMemory.id) else { return }
        if contents.entitlements["com.apple.developer.kernel.increased-memory-limit"] as? Bool != true {
            warnings.append("Apple's profile came without Increased Memory Limit. Refresh the app in a few minutes to get it.".loc)
        }
    }
}

// MARK: - Downloading

/// A download with progress, which `URLSession`'s async calls don't report.
final class Downloader: NSObject, URLSessionDownloadDelegate {
    private let target: URL
    private let progress: (Double?) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?

    private init(target: URL, progress: @escaping (Double?) -> Void) {
        self.target = target
        self.progress = progress
    }

    static func download(_ link: URL, to target: URL, progress: @escaping (Double?) -> Void) async throws {
        let delegate = Downloader(target: target, progress: progress)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: link)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let status = (downloadTask.response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
            failure = "The download answered HTTP %d.".localizeWithFormat(status)
            return
        }
        do {
            try FileManager.default.moveItem(at: location, to: target)
        } catch {
            failure = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error ?? failure {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}
