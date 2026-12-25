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
    /// macOS's as well, on jkcoxson's servers. Since December 2026 they and
    /// the other Mac servers no longer take each other's identities (-45061).
    case newerMac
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
        case .mac, .newerMac: return "Mac ADI"
        case .windows: return "Windows ADI"
        case .pool: return "Pool"
        case .android: return "Android ADI"
        case .unknown: return "Custom".loc
        }
    }

    var tint: Color {
        switch self {
        case .mac, .newerMac: return .green
        case .pool: return Theme.accent2
        case .windows: return .teal
        case .android: return .orange
        case .unknown: return .gray
        }
    }

    /// Whether Apple currently lets a full sign-in through a server like this.
    var isRecommended: Bool { isMac || self == .pool }

    var isMac: Bool { self == .mac || self == .newerMac }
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

    /// The first sign-in starts here. iLoader's is what SideInstaller and
    /// isideload default to since lillq's pool went offline.
    static let defaultURL = "https://ani.iloader.app"
    static let formerDefaultURL = "https://anisette.lillq.me"
}

/// Checked against SideInstaller's list of 2026-12-24, best first. lillq's
/// pool, the default from 1.1 to 1.3.2, is offline with no date for its return
/// and stays last in case it comes back.
let presetAnisetteServers: [AnisetteServerOption] = [
    .init(name: "iLoader", url: "https://ani.iloader.app", library: .mac),
    .init(name: "SideStore (New)", url: "https://new.ani.sidestore.io", library: .mac),
    .init(name: "jkcoxson", url: "https://mac-ani.jkcoxson.com", library: .newerMac),
    .init(name: "jkcoxson 2", url: "https://ani.jkcoxson.com", library: .newerMac),
    .init(name: "StikStore", url: "https://ani3.stikstore.app", library: .mac),
    .init(name: "StikStore 2", url: "https://ani2.stikstore.app", library: .mac),
    .init(name: "iLoader 2", url: "https://ani2.iloader.app", library: .mac),
    .init(name: "SideStore (Windows ADI)", url: "https://win.ani.sidestore.io", library: .windows),
    .init(name: "SideStore (legacy)", url: "https://ani.sidestore.io", library: .android),
    .init(name: "nythepegasus (legacy)", url: "https://ani.npeg.us", library: .android),
    .init(name: "lillq", url: "https://anisette.lillq.me", library: .pool),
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
        case .newerMac: return "newer-mac"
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
        guard var parts = URLComponents(string: s), let scheme = parts.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = parts.host, !host.isEmpty else {
            throw "That doesn't look like a server address.".loc
        }
        // "HTTPS://" typed by autocorrect would break the WebSocket address.
        parts.scheme = scheme
        parts.query = nil
        parts.fragment = nil
        guard let cleaned = parts.string else {
            throw "That doesn't look like a server address.".loc
        }
        return normalized(cleaned)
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
        // With the locale, so digits match the ones SwiftUI writes itself.
        String(format: self.loc, locale: Locale.current, arguments: arguments)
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
    /// Optional client-info override; empty means automatic.
    @AppStorage("CustomClientInfo") var customClientInfo = ""
    /// Capabilities this app has added: "TEAMID|appIdId|CAPABILITY",
    /// newline-separated. Keyed by Apple's id for the App ID, because a new
    /// App ID with an old bundle ID starts without any capability.
    @AppStorage("EnabledCapabilities") private var enabledCapabilitiesRaw = ""
    @Published var session: AppleAPISession?
    @Published var account: Account?
    @Published var team: Team?

    init() {
        // One-time migration: the old default and old Android-ADI defaults no
        // longer sign in, so move anyone still on them to the new default.
        let legacy = ["https://ani.sidestore.io", "https://ani.sidestore.app", "https://ani.neoarz.com"]
        if legacy.contains(AnisetteServers.normalized(anisetteServerURL)) && !UserDefaults.standard.bool(forKey: "MigratedAnisette2026_12") {
            AnisetteDataHelper.shared.switchIdentity(from: anisetteServerURL, to: AnisetteServerOption.defaultURL)
            anisetteServerURL = AnisetteServerOption.defaultURL
        }
        UserDefaults.standard.set(true, forKey: "MigratedAnisette2026_12")
        // lillq's pool, the default until 1.3.2, went offline. Where it was
        // never picked by hand nothing is stored, but the identity in use is
        // still one made for it.
        if !UserDefaults.standard.bool(forKey: "MigratedLillq2026_12") {
            let stored = UserDefaults.standard.string(forKey: "AnisetteServer")
            if stored == nil || AnisetteServers.library(of: stored ?? "") == .pool {
                AnisetteDataHelper.shared.switchIdentity(from: AnisetteServerOption.formerDefaultURL, to: AnisetteServerOption.defaultURL)
                anisetteServerURL = AnisetteServerOption.defaultURL
            }
            UserDefaults.standard.set(true, forKey: "MigratedLillq2026_12")
        }
        // Up to 1.2 the marks were kept by bundle ID and went stale when an
        // App ID expired and was made again.
        UserDefaults.standard.removeObject(forKey: "EnabledBundleIDs")

        AnisetteDataHelper.shared.url = URL(string: anisetteServerURL)
        AnisetteDataHelper.shared.customClientInfo = customClientInfo
    }

    /// Whether moving to `url` ends the current session: a sign-in belongs to
    /// the anisette identity it was made with.
    func changingServerSignsOut(_ url: String) -> Bool {
        session != nil && AnisetteServers.identityGroup(of: anisetteServerURL) != AnisetteServers.identityGroup(of: url)
    }

    /// Returns true if the change ended the current session.
    @discardableResult
    func applyAnisetteServer(_ url: String) -> Bool {
        let old = anisetteServerURL
        let new = AnisetteServers.normalized(url)
        guard AnisetteServers.normalized(old) != new else { return false }
        let endsSession = changingServerSignsOut(new)
        // Keep the identity for the old server's library, and switch to the
        // one saved for the new server's library (or none, to provision).
        AnisetteDataHelper.shared.switchIdentity(from: old, to: new)
        anisetteServerURL = new
        AnisetteDataHelper.shared.url = URL(string: new)
        if endsSession { signOut() }
        return endsSession
    }

    func applyCustomClientInfo(_ value: String) {
        customClientInfo = value.trimmingCharacters(in: .whitespacesAndNewlines)
        AnisetteDataHelper.shared.abandonCurrentRequest()
        AnisetteDataHelper.shared.customClientInfo = customClientInfo
        AnisetteDataHelper.shared.resetClientInfo()
    }

    // MARK: Capabilities

    private var enabledSet: Set<String> {
        Set(enabledCapabilitiesRaw.split(separator: "\n").map(String.init))
    }

    func markedCapabilities(_ appIdId: String) -> Set<String> {
        guard let team else { return [] }
        let prefix = "\(team.identifier)|\(appIdId)|"
        return Set(enabledSet.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
    }

    func markEnabled(_ appIdId: String, capability: String) {
        guard let team else { return }
        var set = enabledSet
        set.insert("\(team.identifier)|\(appIdId)|\(capability)")
        enabledCapabilitiesRaw = set.sorted().joined(separator: "\n")
        objectWillChange.send()
    }

    /// Drops the marks of this team's App IDs that no longer exist.
    func keepMarks(onlyFor appIdIds: Set<String>) {
        guard let team else { return }
        let prefix = "\(team.identifier)|"
        let kept = enabledSet.filter { line in
            guard line.hasPrefix(prefix) else { return true }
            let id = line.dropFirst(prefix.count).prefix { $0 != "|" }
            return appIdIds.contains(String(id))
        }
        enabledCapabilitiesRaw = kept.sorted().joined(separator: "\n")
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

    private var anisetteRefreshedAt = Date.distantPast

    /// Gives the session fresh anisette data. The one-time password in it
    /// expires within a minute or so, so a long session or a batch would
    /// otherwise start failing. Skipped while the current one is still fresh,
    /// so a batch doesn't hammer the anisette server.
    @MainActor
    func refreshAnisette() async {
        guard let session, Date().timeIntervalSince(anisetteRefreshedAt) > 20 else { return }
        do {
            let fresh = try await AnisetteDataHelper.shared.getAnisetteData()
            guard self.session === session else { return }
            session.anisetteData = fresh
            anisetteRefreshedAt = Date()
        } catch {
            LogStore.shared.append("Couldn't refresh anisette data: \(error.localizedDescription)")
        }
    }

    func signOut() {
        session = nil
        account = nil
        team = nil
        isLogin = false
        anisetteRefreshedAt = .distantPast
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

        // StosSign's reason only repeats its description.
        let isAppleError = self is AppleAPIError
        if !isAppleError, let failureReason = localizedError?.failureReason, !failureReason.isEmpty {
            lines.append("Reason: \(failureReason)")
        }

        if !isAppleError, let recoverySuggestion = localizedError?.recoverySuggestion, !recoverySuggestion.isEmpty {
            lines.append("Suggestion: \(recoverySuggestion)")
        }

        // A plain String error bridges to a meaningless NSError; skip that noise.
        if !(self is String), !isAppleError {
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
        // Codes may have been written in Persian digits.
        let t = String(text.lowercased().map { character -> Character in
            guard let digit = character.wholeNumberValue, (0...9).contains(digit) else { return character }
            return Character(String(digit))
        })
        if t.contains("-20970") {
            return "Apple doesn't know this Apple ID; the password wasn't checked. Look for a typo in the address and enter it in full, as in name@icloud.com. Many tries in a row can lock the account.".loc
        }
        if t.contains("-29004") {
            return "Apple refused every new device identity this time; since December 2026 it takes only a few of them, at random. Nothing is wrong with your account. Try again.".loc
        }
        if t.contains("-80046") {
            return "Apple refuses this anisette server's kind (Android ADI). Pick a Mac ADI server in Settings › Anisette, then sign in again.".loc
        }
        if t.contains("session has expired") || t.contains("(1100)") {
            return "Your Apple session has expired. Sign out in Settings and sign in again.".loc
        }
        if t.range(of: #"\b503\b"#, options: .regularExpression) != nil || t.contains("-80045") || t.contains("service temporarily unavailable") {
            return "Apple turned this client away. Choose a Mac ADI server, leave Client Info on Automatic, and try again in a few minutes.".loc
        }
        if t.contains("-23782") || t.contains("10.13 or later") {
            return "Apple wants a newer Mac. Leave Client Info on Automatic (it reports macOS 26.6) and try again.".loc
        }
        if t.contains("-22410") || t.contains("-45061") || t.contains("adi_pb too large") || t.contains("not provisioned") {
            return "The anisette identity doesn't fit this server. Use Troubleshooting › Reset Anisette Identity, then sign in again.".loc
        }
        if t.contains("incorrect credentials") || t.contains("-20101") || (t.contains("incorrect") && t.contains("password")) {
            return "The Apple ID or password is wrong.".loc
        }
        if t.contains("incorrect verification code") || t.contains("-21669") {
            return "The verification code is wrong or has expired. Sign in again to get a new one.".loc
        }
        if t.contains("locked account") || t.contains("-20209") {
            return "Apple has locked this Apple ID. Unlock it at iforgot.apple.com, then sign in again.".loc
        }
        if t.contains("invalid anisette data") || t.contains("-22421") {
            return "Apple didn't accept this server's data. Try again, or choose another server in Settings › Anisette.".loc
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
