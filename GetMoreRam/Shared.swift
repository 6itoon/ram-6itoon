//
//  Shared.swift
//  ram 6itoon
//

import SwiftUI
import UIKit
import StosSign_API
import StosSign_Auth
import StosSign_Common

// MARK: - Anisette servers

/// The Apple ADI library an anisette server makes its data with.
///
/// An anisette identity (adi.pb + local user) provisioned through one server
/// only works with servers on the same library; the others answer it with
/// -45061 ("not provisioned") or "adi_pb too large". Knowing the library lets
/// the app keep one identity per library and switch between them without
/// provisioning again. (Approach from SideInstaller / isideload.)
enum ADILibrary: String, Codable {
    /// macOS's ADI library. Works for sign-in (Dec 2026).
    case mac
    /// Windows's ADI library (iTunes / iCloud for Windows).
    case windows
    /// lillq's pool: identities that work nowhere else.
    case pool
    /// Android's library (old community servers). Since 2026-10-21 Apple
    /// refuses the developer token from these with -80046.
    case android
    /// A server we know nothing about.
    case unknown

    var label: String {
        switch self {
        case .mac: return "Mac ADI"
        case .windows: return "Windows ADI"
        case .pool: return "Pool"
        case .android: return "Android ADI"
        case .unknown: return "Custom".loc
        }
    }

    var tint: Color {
        switch self {
        case .mac: return .green
        case .pool: return Theme.accent2
        case .windows: return .teal
        case .android: return .orange
        case .unknown: return .gray
        }
    }

    /// Whether Apple currently lets a full sign-in through a server like this.
    var isRecommended: Bool { self == .mac || self == .pool }
}

struct AnisetteServerOption: Identifiable, Hashable {
    let id: String
    let name: String
    let url: String
    let library: ADILibrary
    let isCustom: Bool

    init(name: String, url: String, library: ADILibrary, isCustom: Bool = false) {
        self.id = isCustom ? "custom" : url
        self.name = name
        self.url = url
        self.library = library
        self.isCustom = isCustom
    }

    static let customOption = AnisetteServerOption(name: "Custom…", url: "", library: .unknown, isCustom: true)

    /// The first sign-in starts here: a pool that checks hourly which clients
    /// Apple lets through.
    static let defaultURL = "https://anisette.lillq.me"
}

/// Servers known to work in December 2026, best first. jkcoxson's and
/// StikStore's former "Windows ADI" servers moved to the macOS library around
/// 2026-10-22, so they're labelled for what they run now.
let presetAnisetteServers: [AnisetteServerOption] = [
    .init(name: "lillq (Pool)", url: "https://anisette.lillq.me", library: .pool),
    .init(name: "SideStore (New)", url: "https://new.ani.sidestore.io", library: .mac),
    .init(name: "jkcoxson", url: "https://mac-ani.jkcoxson.com", library: .mac),
    .init(name: "jkcoxson 2", url: "https://ani.jkcoxson.com", library: .mac),
    .init(name: "iLoader", url: "https://ani.iloader.app", library: .mac),
    .init(name: "StikStore", url: "https://ani3.stikstore.app", library: .mac),
    .init(name: "StikStore 2", url: "https://ani2.stikstore.app", library: .mac),
    .init(name: "SideStore (Windows ADI)", url: "https://win.ani.sidestore.io", library: .windows),
    .init(name: "SideStore (legacy)", url: "https://ani.sidestore.io", library: .android),
    .init(name: "nythepegasus (legacy)", url: "https://ani.npeg.us", library: .android),
    .customOption,
]

enum AnisetteServers {
    /// `url` without trailing slashes or whitespace, so equal servers compare equal.
    static func normalized(_ url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    static func library(of url: String) -> ADILibrary {
        let key = normalized(url).lowercased()
        if let preset = presetAnisetteServers.first(where: { !$0.isCustom && normalized($0.url).lowercased() == key }) {
            return preset.library
        }
        return .unknown
    }

    /// The key an anisette identity is stored under. Servers on the same
    /// (known) library share one; any other server gets its own.
    static func identityGroup(of url: String) -> String {
        switch library(of: url) {
        case .mac: return "mac"
        case .windows: return "windows"
        case .pool: return "pool"
        case .android: return "android"
        case .unknown: return "url:" + normalized(url).lowercased()
        }
    }

    /// Validates a user-typed server address. Returns the cleaned URL or throws.
    static func validate(_ input: String) throws -> String {
        var s = normalized(input)
        if !s.isEmpty, !s.contains("://") { s = "https://" + s }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = url.host, !host.isEmpty else {
            throw "That doesn't look like a server address.".loc
        }
        return s
    }
}

// MARK: - Alerts

class AlertHelper<T> : ObservableObject {
    @Published var show = false
    private var result : T?
    private var c : CheckedContinuation<Void, Never>? = nil

    func open() async -> T? {
        await withCheckedContinuation { c in
            self.c = c
            Task { await MainActor.run {
                self.show = true
            }}
        }
        return self.result
    }

    func close(result: T?) {
        if let c {
            self.result = result
            c.resume()
            self.c = nil
        }
        DispatchQueue.main.async {
            self.show = false
        }
    }
}
typealias YesNoHelper = AlertHelper<Bool>

class InputHelper : AlertHelper<String> {
    @Published var initVal = ""

    func open(initVal: String) async -> String? {
        self.initVal = initVal
        return await super.open()
    }

    override func open() async -> String? {
        self.initVal = ""
        return await super.open()
    }
}

// MARK: - Strings

extension String: @retroactive Error {}
extension String: @retroactive LocalizedError {
    public var errorDescription: String? { return self }

    var loc: String {
        let message = NSLocalizedString(self, comment: "")
        if message != self {
            return message
        }
        return self
    }

    func localizeWithFormat(_ arguments: CVarArg...) -> String{
        String(format: self.loc, arguments: arguments)
    }
}

// MARK: - Haptics

enum Haptics {
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
}

// MARK: - Shared state

class SharedModel: ObservableObject {
    @Published var isLogin = false
    @AppStorage("AnisetteServer") var anisetteServerURL = AnisetteServerOption.defaultURL
    @AppStorage("AnisetteServerPresetId") var anisettePresetId = AnisetteServerOption.defaultURL
    /// Optional client-info override; empty means automatic.
    @AppStorage("CustomClientInfo") var customClientInfo = ""
    /// Bundle IDs this app has added Increased Memory Limit to, per team
    /// ("TEAMID|bundle.id"), newline-separated.
    @AppStorage("EnabledBundleIDs") private var enabledBundleIDsRaw = ""
    @Published var session: AppleAPISession?
    @Published var account: Account?
    @Published var team: Team?

    init() {
        // One-time migration: the old default and old Android-ADI defaults no
        // longer sign in, so move anyone still on them to the new default.
        let legacy = ["https://ani.sidestore.io", "https://ani.sidestore.app", "https://ani.neoarz.com"]
        if legacy.contains(AnisetteServers.normalized(anisetteServerURL)) && !UserDefaults.standard.bool(forKey: "MigratedAnisette2026_12") {
            anisetteServerURL = AnisetteServerOption.defaultURL
            anisettePresetId = AnisetteServerOption.defaultURL
        }
        UserDefaults.standard.set(true, forKey: "MigratedAnisette2026_12")

        AnisetteDataHelper.shared.url = URL(string: anisetteServerURL)
        AnisetteDataHelper.shared.customClientInfo = customClientInfo
    }

    func applyAnisetteServer(_ url: String) {
        let old = anisetteServerURL
        let new = AnisetteServers.normalized(url)
        guard AnisetteServers.normalized(old) != new else { return }
        // Keep the identity for the old server's library, and switch to the
        // one saved for the new server's library (or none, to provision).
        AnisetteDataHelper.shared.switchIdentity(from: old, to: new)
        anisetteServerURL = new
        AnisetteDataHelper.shared.url = URL(string: new)
    }

    func applyCustomClientInfo(_ value: String) {
        customClientInfo = value.trimmingCharacters(in: .whitespacesAndNewlines)
        AnisetteDataHelper.shared.customClientInfo = customClientInfo
        AnisetteDataHelper.shared.resetClientInfo()
    }

    // MARK: Capabilities

    /// Capabilities added by this app, per team and bundle ID:
    /// "TEAMID|bundle.id|CAPABILITY", newline-separated. Lines from 1.1 have
    /// no capability part and mean Increased Memory Limit.
    private var enabledSet: Set<String> {
        Set(enabledBundleIDsRaw.split(separator: "\n").map(String.init))
    }

    func markedCapabilities(_ bundleID: String) -> Set<String> {
        guard let team else { return [] }
        let prefix = "\(team.identifier)|\(bundleID)"
        var result = Set<String>()
        for line in enabledSet where line == prefix || line.hasPrefix(prefix + "|") {
            if line == prefix {
                result.insert(Capability.increasedMemory.id)
            } else {
                result.insert(String(line.dropFirst(prefix.count + 1)))
            }
        }
        return result
    }

    func markEnabled(_ bundleID: String, capability: String) {
        guard let team else { return }
        var set = enabledSet
        set.insert("\(team.identifier)|\(bundleID)|\(capability)")
        enabledBundleIDsRaw = set.sorted().joined(separator: "\n")
        objectWillChange.send()
    }

    func forgetMarks(_ bundleID: String) {
        guard let team else { return }
        let prefix = "\(team.identifier)|\(bundleID)"
        enabledBundleIDsRaw = enabledSet
            .filter { $0 != prefix && !$0.hasPrefix(prefix + "|") }
            .sorted().joined(separator: "\n")
        objectWillChange.send()
    }

    /// Capabilities chosen for "Apply" and "Enable All", comma-separated.
    @AppStorage("SelectedCapabilities") var selectedCapabilitiesRaw = Capability.defaultIDs.joined(separator: ",")

    var selectedCapabilities: [String] {
        let chosen = Set(selectedCapabilitiesRaw.split(separator: ",").map(String.init))
        return Capability.all.map(\.id).filter { chosen.contains($0) }
    }

    func setCapability(_ id: String, selected: Bool) {
        var chosen = Set(selectedCapabilities)
        if selected { chosen.insert(id) } else { chosen.remove(id) }
        if chosen.isEmpty { chosen.insert(Capability.increasedMemory.id) }
        selectedCapabilitiesRaw = Capability.all.map(\.id).filter { chosen.contains($0) }.joined(separator: ",")
        objectWillChange.send()
    }

    // MARK: Reminders

    @AppStorage("ExpiryReminders") var expiryReminders = false

    /// Gives the session fresh anisette data. The one-time password in it
    /// expires within minutes, so a long session or a batch would otherwise
    /// start failing (idea from SideInstaller's per-request headers).
    func refreshAnisette() async {
        guard let session else { return }
        if let fresh = try? await AnisetteDataHelper.shared.getAnisetteData() {
            session.anisetteData = fresh
        }
    }

    func signOut() {
        session = nil
        account = nil
        team = nil
        isLogin = false
    }
}

class DataManager {
    static let shared = DataManager()
    let model = SharedModel()
}

// MARK: - Errors

extension Error {
    var detailedDescription: String {
        let localizedError = self as? LocalizedError
        var lines: [String] = []

        if let description = localizedError?.errorDescription, !description.isEmpty {
            lines.append(description)
        } else {
            let nsError = self as NSError
            lines.append(nsError.localizedDescription)
        }

        if let failureReason = localizedError?.failureReason, !failureReason.isEmpty {
            lines.append("Reason: \(failureReason)")
        }

        if let recoverySuggestion = localizedError?.recoverySuggestion, !recoverySuggestion.isEmpty {
            lines.append("Suggestion: \(recoverySuggestion)")
        }

        // A plain String error bridges to a meaningless NSError; skip that noise.
        if !(self is String) {
            let nsError = self as NSError
            if nsError.domain != NSCocoaErrorDomain || nsError.code != 0 {
                lines.append("Domain: \(nsError.domain)")
                lines.append("Code: \(nsError.code)")
            }

            if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
                lines.append("Underlying: \(underlying.detailedDescription)")
            }
        }

        if let hint = ErrorHints.hint(for: lines.joined(separator: "\n")) {
            lines.append("")
            lines.append("💡 " + hint)
        }

        return lines.joined(separator: "\n")
    }
}

/// Plain-language advice for the sign-in errors people actually hit.
enum ErrorHints {
    static func hint(for text: String) -> String? {
        let t = text.lowercased()
        if t.contains("-80046") {
            return "Apple refuses this anisette server's kind (Android ADI). Pick a Mac ADI server or lillq in Settings › Anisette, then sign in again.".loc
        }
        if t.contains("503") || t.contains("-80045") || t.contains("service temporarily unavailable") {
            return "Apple turned this client away. Choose lillq or a Mac ADI server, leave Client Info on Automatic, and try again in a few minutes.".loc
        }
        if t.contains("-23782") || t.contains("10.13 or later") {
            return "Apple wants a newer Mac. Leave Client Info on Automatic (it reports macOS 26.6) and try again.".loc
        }
        if t.contains("-22410") || t.contains("-45061") || t.contains("adi_pb too large") || t.contains("not provisioned") {
            return "The anisette identity doesn't fit this server. Use Troubleshooting › Reset Anisette Identity, then sign in again.".loc
        }
        if t.contains("-20101") || t.contains("incorrect") && t.contains("password") {
            return "The Apple ID or password is wrong.".loc
        }
        if t.contains("-36607") || t.contains("timed out") || t.contains("-1001") {
            return "The network timed out. Check your connection or try another anisette server.".loc
        }
        if t.contains("-1009") || t.contains("offline") {
            return "You appear to be offline.".loc
        }
        return nil
    }
}
