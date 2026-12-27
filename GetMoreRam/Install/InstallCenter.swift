//
//  InstallCenter.swift
//  ram 6itoon
//
//  Everything installing needs to remember: the pairing file, the
//  certificate, and what was installed.
//

import Combine
import Foundation
import InstallKit
import StosSign_API
import StosSign_Common
import UIKit

/// An app this app installed.
struct InstalledRecord: Codable, Identifiable, Equatable {
    /// Its bundle identifier on this iPhone.
    let id: String
    var name: String
    var version: String
    var teamID: String
    /// Bundle identifiers with a profile each: the app and its extensions.
    var components: [String]
    var expires: Date?
    var installed: Date
    var hasIcon: Bool
    /// The certificate's; missing in records from 1.5.
    var serial: String?
}

@MainActor
final class InstallCenter: ObservableObject {
    static let shared = InstallCenter()

    @Published private(set) var pairing: PairingKind = []
    @Published private(set) var network: NetworkState = .none
    @Published private(set) var records: [InstalledRecord] = []
    /// The app the install sheet is about.
    @Published var job: InstallJob?
    /// Answers to a file or link handed to the app, shown once.
    @Published var notice: String?
    /// Whether `notice` is good news.
    private(set) var noticeIsGood = false
    /// Records with a refresh or removal under way.
    @Published private(set) var busy: Set<String> = []

    private(set) var pairingFile: Data?
    /// Until when an answer of SideStore's is expected. Saved, because iOS may
    /// end this app while SideStore is in front.
    private var awaitingPairing: Date {
        get { UserDefaults.standard.object(forKey: "InstallAwaitingPairing") as? Date ?? .distantPast }
        set { UserDefaults.standard.set(newValue, forKey: "InstallAwaitingPairing") }
    }
    private var awaitingCertificate: Date {
        get { UserDefaults.standard.object(forKey: "InstallAwaitingCertificate") as? Date ?? .distantPast }
        set { UserDefaults.standard.set(newValue, forKey: "InstallAwaitingCertificate") }
    }
    private var watcher: AnyCancellable?
    /// SideStore answers the same WireGuard tunnel, and while it's in the
    /// background it can still hold the port.
    private var loopbackBlocked = false

    private init() {
        if let file = Keychain.shared.installData(for: "pairing") {
            let kind = PairingKind(of: file)
            if !kind.isEmpty {
                pairingFile = file
                pairing = kind
            }
        }
        if let data = try? Data(contentsOf: Self.recordsFile),
           let saved = try? JSONDecoder().decode([InstalledRecord].self, from: data) {
            records = saved
        }
        Self.clearLeftovers()
    }

    // MARK: Pairing file

    /// Throws a readable message when `data` isn't a pairing file.
    func setPairing(_ data: Data) throws {
        let kind = PairingKind(of: data)
        guard !kind.isEmpty else { throw "This isn't a pairing file.".loc }
        Keychain.shared.setInstallData(data, for: "pairing")
        pairingFile = data
        pairing = kind
        LogStore.shared.append("Pairing file imported (kind \(kind.rawValue))")
        updateLoopback()
    }

    func removePairing() {
        Keychain.shared.setInstallData(nil, for: "pairing")
        pairingFile = nil
        pairing = []
        updateLoopback()
    }

    // MARK: Certificate

    /// One that came from SideStore before anyone was signed in counts for
    /// whichever team is asked about; Apple's list tells whether it belongs.
    private static let anyTeam = "any"

    func identity(for teamID: String) -> SigningIdentity? {
        guard let data = Keychain.shared.installData(for: "identity.\(teamID)")
                ?? Keychain.shared.installData(for: "identity.\(Self.anyTeam)") else { return nil }
        return try? JSONDecoder().decode(SigningIdentity.self, from: data)
    }

    func setIdentity(_ identity: SigningIdentity?, for teamID: String) {
        Keychain.shared.setInstallData(nil, for: "identity.\(Self.anyTeam)")
        Keychain.shared.setInstallData(identity.flatMap { try? JSONEncoder().encode($0) }, for: "identity.\(teamID)")
        objectWillChange.send()
    }

    // MARK: SideStore

    /// SideStore answers these links with one of ours; see `open(_:)`.
    func askSideStoreForPairing() -> URL? {
        awaitingPairing = Date().addingTimeInterval(600)
        return URL(string: "sidestore://pairing?urlname=ram6itoon")
    }

    func askSideStoreForCertificate() -> URL? {
        awaitingCertificate = Date().addingTimeInterval(600)
        let template = "ram6itoon://certificate?data=$(BASE64_CERT)&password=$(PASSWORD)"
        // Everything but letters and digits, so the template stays one value.
        guard let encoded = template.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "sidestore://certificate?callback_template=\(encoded)")
    }

    /// A link to this app: SideStore's answers, or an app to install.
    func open(_ url: URL) {
        noticeIsGood = false
        if url.isFileURL {
            Task { await openPackage(at: url) }
            return
        }
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let query = parts.queryItems ?? []
        func value(_ name: String) -> String? {
            query.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        switch parts.host?.lowercased() {
        case "pairingfile":
            // Any app can open a link; only take what was asked for.
            guard awaitingPairing > Date() else { return }
            awaitingPairing = .distantPast
            do {
                guard let data = value("data").flatMap(Self.decoded(base64:)) else { throw "This isn't a pairing file.".loc }
                try setPairing(data)
                succeed("The pairing file is in.".loc)
            } catch {
                notice = error.localizedDescription
            }
        case "certificate":
            guard awaitingCertificate > Date() else { return }
            awaitingCertificate = .distantPast
            guard let data = value("data").flatMap(Self.decoded(base64:)),
                  let identity = SigningIdentity(p12: data, password: value("password") ?? "") else {
                notice = "SideStore's certificate couldn't be read.".loc
                return
            }
            setIdentity(identity, for: DataManager.shared.model.team?.identifier ?? Self.anyTeam)
            LogStore.shared.append("Certificate imported from SideStore")
            succeed("SideStore's certificate is in. Both apps now sign with the same one.".loc)
        case "install":
            guard let link = value("url").flatMap(URL.init(string:)), link.scheme?.lowercased() == "https" else { return }
            begin(InstallJob(link: link, name: link.deletingPathExtension().lastPathComponent, iconURL: nil))
        default:
            break
        }
    }

    private func succeed(_ text: String) {
        noticeIsGood = true
        notice = text
        Haptics.success()
    }

    /// Links turn "+" into a space, and some senders drop the padding.
    static func decoded(base64 text: String) -> Data? {
        var clean = text.replacingOccurrences(of: " ", with: "+")
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        clean = String(clean.filter { $0 != "=" && !$0.isWhitespace })
        clean += String(repeating: "=", count: (4 - clean.count % 4) % 4)
        return Data(base64Encoded: clean)
    }

    // MARK: Starting an install

    func begin(_ job: InstallJob) {
        guard self.job?.isRunning != true else {
            notice = "Wait until the current install is finished.".loc
            return
        }
        self.job = job
    }

    /// Takes an .ipa from Files or another app. The copy is ours, so the
    /// original may go away meanwhile.
    func openPackage(at url: URL) async {
        do {
            let copy = try await Task.detached(priority: .userInitiated) { () -> URL in
                let secured = url.startAccessingSecurityScopedResource()
                defer { if secured { url.stopAccessingSecurityScopedResource() } }
                let copy = Self.newPackageFile()
                // What the picker and the share sheet leave here is ours to move.
                let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
                if url.resolvingSymlinksInPath().path.hasPrefix(home),
                   (try? FileManager.default.moveItem(at: url, to: copy)) != nil { return copy }
                try FileManager.default.copyItem(at: url, to: copy)
                return copy
            }.value
            let info: PackageInfo
            do {
                info = try await Task.detached { try PackageInfo(ipa: copy) }.value
            } catch {
                try? FileManager.default.removeItem(at: copy)
                throw "There's no app in this file.".loc
            }
            begin(InstallJob(file: copy, info: info))
        } catch {
            notice = error.localizedDescription
        }
    }

    nonisolated static func newPackageFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("package-\(UUID().uuidString).ipa")
    }

    /// Unpacked apps are big; none survive a crash or a force quit.
    private static func clearLeftovers() {
        Task.detached(priority: .utility) {
            let folder = FileManager.default.temporaryDirectory
            let limit = Date().addingTimeInterval(-60)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where name.hasPrefix("install-") || name.hasPrefix("package-") {
                let item = folder.appendingPathComponent(name)
                let made = (try? FileManager.default.attributesOfItem(atPath: item.path))?[.creationDate] as? Date
                if (made ?? .distantPast) < limit { try? FileManager.default.removeItem(at: item) }
            }
        }
    }

    // MARK: Connection

    /// Called while the app is in front. The WireGuard end listens on a port
    /// SideStore wants too, so it's given back when the app goes away.
    func becameActive() {
        updateLoopback()
        refreshNetwork()
        watcher = Timer.publish(every: 3, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.refreshNetwork() }
    }

    func wentAway() {
        watcher = nil
        if job?.isRunning != true { Loopback.stop() }
    }

    func updateLoopback() {
        guard pairing.contains(.remote) else {
            loopbackBlocked = false
            Loopback.stop()
            return
        }
        do {
            try Loopback.start()
            loopbackBlocked = false
        } catch {
            if !loopbackBlocked { LogStore.shared.append("Loopback: \(error.localizedDescription)") }
            loopbackBlocked = true
        }
    }

    func refreshNetwork() {
        if loopbackBlocked { updateLoopback() }
        let state = NetworkState.current()
        if state != network { network = state }
    }

    /// Whether the pairing file has a way to connect right now.
    var canConnect: Bool {
        (pairing.contains(.lockdown) && !network.own.isEmpty) || (pairing.contains(.remote) && network.vpn != nil)
    }

    func connect() async throws -> DeviceLink {
        guard let pairingFile else { throw InstallProblem.noPairing }
        updateLoopback()
        do {
            let link: DeviceLink
            do {
                link = try await DeviceLink.connect(pairingFile: pairingFile)
            } catch let error as EngineError where error.code == "no_route" && NetworkState.current().vpn != nil && !loopbackBlocked {
                // WireGuard takes a few seconds to notice that this end is
                // back, after the app was away.
                try await Task.sleep(for: .seconds(1))
                link = try await DeviceLink.connect(pairingFile: pairingFile)
            }
            LogStore.shared.append("Connected to this iPhone (\(link.info.route))")
            return link
        } catch let error as EngineError {
            if loopbackBlocked && error.code == "no_route" {
                throw InstallProblem(title: "SideStore is holding the loopback VPN".loc,
                                     advice: "Both apps answer the same tunnel. Close SideStore in the app switcher, then try again.".loc,
                                     detail: error.message)
            }
            throw InstallProblem(connecting: error)
        }
    }

    // MARK: Installed apps

    private static var support: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Install")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static var recordsFile: URL { support.appendingPathComponent("installed.json") }

    static func iconFile(of id: String) -> URL { support.appendingPathComponent("\(id).png") }

    func remember(_ record: InstalledRecord, icon: UIImage?) {
        var record = record
        if let png = icon?.pngData() {
            record.hasIcon = (try? png.write(to: Self.iconFile(of: record.id))) != nil
        }
        records.removeAll { $0.id == record.id }
        records.insert(record, at: 0)
        saveRecords()
    }

    func forget(_ id: String) {
        records.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: Self.iconFile(of: id))
        saveRecords()
    }

    private func saveRecords() {
        try? JSONEncoder().encode(records).write(to: Self.recordsFile, options: .atomic)
    }

    /// Another seven days: new profiles for the app and its extensions.
    func refresh(_ record: InstalledRecord) async throws {
        guard !busy.contains(record.id) else { return }
        guard let session = DataManager.shared.model.session, let team = DataManager.shared.model.team else {
            throw InstallProblem.signedOut
        }
        guard team.identifier == record.teamID else {
            throw "This app was signed with another account's team.".loc
        }
        busy.insert(record.id)
        defer { busy.remove(record.id) }
        let link = try await connect()
        await DataManager.shared.model.refreshAnisette()
        guard try await link.userApps().contains(where: { $0.id == record.id }) else {
            forget(record.id)
            throw "This app isn't on the iPhone any more, so it was taken off the list.".loc
        }
        // A new profile helps only an app signed with a certificate that's
        // still good.
        let again = "The certificate this app was signed with is gone. Install the app again.".loc
        guard let identity = try await Provisioning.savedIdentity(team: team, session: session),
              record.serial == nil || record.serial == identity.serial else { throw again }
        let listing = try await PortalAPI.listAppIDs(team: team, session: session)
        var expires: Date?
        for component in record.components {
            guard let appID = listing.items.first(where: { $0.appID.bundleIdentifier == component })?.appID else {
                throw "An App ID of this app is gone. Install the app again.".loc
            }
            let profile = try await Provisioning.freshProfile(for: appID, identity: identity, udid: link.info.udid,
                                                              team: team, session: session)
            try await link.install(profile: profile.data)
            if let date = profile.expires { expires = min(expires ?? date, date) }
        }
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index].expires = expires
            saveRecords()
        }
        LogStore.shared.append("Refreshed \(record.id)")
    }

    func uninstall(_ record: InstalledRecord) async throws {
        guard !busy.contains(record.id) else { return }
        busy.insert(record.id)
        defer { busy.remove(record.id) }
        let link = try await connect()
        try await link.uninstall(bundleID: record.id)
        forget(record.id)
    }
}
