//
//  AppPackage.swift
//  InstallKit
//
//  An .ipa: what it says about itself, and getting it ready to be signed for
//  another team.
//

import CSigner
import Foundation

public enum PackageError: Error, Equatable {
    /// Not a zip, or no app in it.
    case notAnApp
    /// Straight from the App Store, still encrypted.
    case encrypted
    case unpack
    case pack
    case sign(String)
}

/// What an .ipa says about its app, read without unpacking it.
public struct PackageInfo: Equatable, Sendable {
    public let name: String
    public let bundleID: String
    public let version: String
    public let minimumOS: String?
    /// A PNG as Xcode writes them, which only iOS itself can read.
    public let icon: Data?

    public init(ipa: URL) throws {
        guard let data = Self.read("Info.plist", in: ipa),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty else {
            throw PackageError.notAnApp
        }
        self.bundleID = bundleID
        name = Self.name(in: info) ?? bundleID
        version = info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"] as? String ?? ""
        minimumOS = info["MinimumOSVersion"] as? String
        icon = Self.iconFiles(in: info).lazy.compactMap { Self.read($0, in: ipa) }.first
    }

    static func name(in info: [String: Any]) -> String? {
        [info["CFBundleDisplayName"], info["CFBundleName"]].lazy
            .compactMap { $0 as? String }.first { !$0.isEmpty }
    }

    private static func read(_ file: String, in ipa: URL) -> Data? {
        var buffer = CSBuffer()
        return cs_read_app_file(ipa.path, file, &buffer) ? buffer.take() : nil
    }

    /// The home screen icon's files, biggest first.
    private static func iconFiles(in info: [String: Any]) -> [String] {
        let icons = info["CFBundleIcons"] as? [String: Any] ?? info["CFBundleIcons~ipad"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let names = primary?["CFBundleIconFiles"] as? [String] ?? info["CFBundleIconFiles"] as? [String] ?? []
        return names.reversed().flatMap { name -> [String] in
            let base = name.hasSuffix(".png") ? String(name.dropLast(4)) : name
            return ["\(base)@3x.png", "\(base)@2x.png", "\(base)@2x~ipad.png", "\(base).png"]
        }
    }
}

/// An unpacked app on its way to being signed.
public final class AppPackage {
    public struct Component: Equatable {
        public let folder: URL
        /// The identifier it gets, made for the team.
        public let bundleID: String
        public let name: String
        /// App groups it was built with.
        public let groups: [String]
        public let isExtension: Bool
    }

    private let workspace: URL
    private let app: URL
    public private(set) var components: [Component] = []
    public var main: Component { components[0] }

    /// Unpacks into a folder of its own, deleted with the object.
    public init(ipa: URL) throws {
        workspace = FileManager.default.temporaryDirectory.appendingPathComponent("install-\(UUID().uuidString)")
        let contents = workspace.appendingPathComponent("contents")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        guard cs_extract(ipa.path, contents.path) else {
            try? FileManager.default.removeItem(at: workspace)
            throw PackageError.unpack
        }
        let payload = contents.appendingPathComponent("Payload")
        let found = try? FileManager.default.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil)
        guard let app = found?.first(where: { $0.pathExtension == "app" }) else {
            try? FileManager.default.removeItem(at: workspace)
            throw PackageError.notAnApp
        }
        self.app = app
    }

    deinit { try? FileManager.default.removeItem(at: workspace) }

    // MARK: Preparing

    /// Gives the app, and its extensions if they stay, identifiers that belong
    /// to the team, the way SideStore and AltStore do: "com.app" becomes
    /// "com.app.TEAMID". The same app installed by either is updated in place.
    public func prepare(teamID: String, keepExtensions: Bool) throws {
        var info = try Self.info(of: app)
        guard let original = info["CFBundleIdentifier"] as? String,
              let executable = info["CFBundleExecutable"] as? String else { throw PackageError.notAnApp }
        if cs_is_encrypted(app.appendingPathComponent(executable).path) { throw PackageError.encrypted }

        // A free account has no use for a watch app, and App Store leftovers
        // break installing.
        var unwanted = ["Watch", "com.apple.WatchPlaceholder", "SC_Info", "_CodeSignature"]
        if !keepExtensions { unwanted += ["PlugIns", "Extensions"] }
        for folder in unwanted { try? FileManager.default.removeItem(at: app.appendingPathComponent(folder)) }

        let identifier = Self.identifier(original, for: teamID)
        let groups = Self.groups(of: app.appendingPathComponent(executable))
        let name = PackageInfo.name(in: info) ?? original
        info["CFBundleIdentifier"] = identifier
        info["ALTBundleIdentifier"] = original
        if !groups.isEmpty { info["ALTAppGroups"] = groups.map { Self.identifier($0, for: teamID) } }
        info.removeValue(forKey: "UISupportedDevices")
        try Self.write(info, to: app)
        components = [Component(folder: app, bundleID: identifier, name: name, groups: groups, isExtension: false)]

        for folder in Self.extensions(in: app) {
            guard var info = try? Self.info(of: folder),
                  let own = info["CFBundleIdentifier"] as? String,
                  let executable = info["CFBundleExecutable"] as? String else {
                // Nothing iOS could load; left in, it would stop the install.
                try? FileManager.default.removeItem(at: folder)
                continue
            }
            // An extension's identifier has to start with its app's.
            let tail = own.hasPrefix(original + ".") ? String(own.dropFirst(original.count + 1))
                : own.split(separator: ".").last.map(String.init) ?? folder.deletingPathExtension().lastPathComponent
            let groups = Self.groups(of: folder.appendingPathComponent(executable))
            info["CFBundleIdentifier"] = "\(identifier).\(tail)"
            info["ALTBundleIdentifier"] = own
            if !groups.isEmpty { info["ALTAppGroups"] = groups.map { Self.identifier($0, for: teamID) } }
            try Self.write(info, to: folder)
            components.append(Component(folder: folder, bundleID: "\(identifier).\(tail)",
                                        name: "\(name) \(folder.deletingPathExtension().lastPathComponent)",
                                        groups: groups, isExtension: true))
        }
    }

    /// How many extensions the app comes with.
    public var extensionCount: Int { Self.extensions(in: app).count }

    public static func identifier(_ original: String, for teamID: String) -> String {
        original.hasSuffix("." + teamID) ? original : "\(original).\(teamID)"
    }

    private static func extensions(in app: URL) -> [URL] {
        ["PlugIns", "Extensions"].flatMap { folder in
            (try? FileManager.default.contentsOfDirectory(at: app.appendingPathComponent(folder),
                                                          includingPropertiesForKeys: nil)) ?? []
        }
        .filter { $0.pathExtension == "appex" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func info(of bundle: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: bundle.appendingPathComponent("Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw PackageError.notAnApp
        }
        return info
    }

    private static func write(_ info: [String: Any], to bundle: URL) throws {
        // XML, because that's what the signer reads.
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: bundle.appendingPathComponent("Info.plist"))
    }

    private static func groups(of executable: URL) -> [String] {
        var buffer = CSBuffer()
        guard cs_entitlements(executable.path, &buffer),
              let plist = (try? PropertyListSerialization.propertyList(from: buffer.take(), format: nil)) as? [String: Any]
        else { return [] }
        return plist["com.apple.security.application-groups"] as? [String] ?? []
    }

    // MARK: Signing

    /// Signs with one profile per component, keyed by bundle identifier, and
    /// packs the result. The .ipa goes away with this object.
    public func sign(with identity: SigningIdentity, profiles: [String: Data]) throws -> URL {
        let folder = workspace.appendingPathComponent("signing")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let p12 = folder.appendingPathComponent("identity.p12")
        try identity.p12.write(to: p12, options: .completeFileProtectionUntilFirstUserAuthentication)

        var paths: [String] = []
        for (index, component) in components.enumerated() {
            guard let profile = profiles[component.bundleID] else {
                throw PackageError.sign("no profile for \(component.bundleID)")
            }
            let file = folder.appendingPathComponent("\(index).mobileprovision")
            try profile.write(to: file)
            try profile.write(to: component.folder.appendingPathComponent("embedded.mobileprovision"))
            paths.append(file.path)
        }

        let arguments = paths.map { UnsafePointer(strdup($0)) }
        defer { arguments.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        if let message = cs_sign(app.path, p12.path, identity.password, arguments, arguments.count) {
            defer { cs_text_free(message) }
            throw PackageError.sign(Self.lastLine(of: String(cString: message)))
        }

        let ipa = workspace.appendingPathComponent("signed.ipa")
        // Level 1: the file only travels inside this iPhone.
        guard cs_archive(workspace.appendingPathComponent("contents").path, ipa.path, 1) else { throw PackageError.pack }
        try? FileManager.default.removeItem(at: workspace.appendingPathComponent("contents"))
        return ipa
    }

    /// The signer explains itself at length; the last line is the verdict.
    private static func lastLine(of text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "> \t")) }
            .filter { !$0.isEmpty }
        return lines.last ?? text
    }
}

/// The parts of a provisioning profile that matter here.
public struct ProfileContents {
    public let expires: Date?
    public let created: Date?
    public let devices: [String]
    public let certificates: [Data]
    public let entitlements: [String: Any]

    /// A profile is a signed message around a plain XML plist.
    public init?(_ profile: Data) {
        guard let start = profile.range(of: Data("<?xml".utf8)),
              let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
              let plist = (try? PropertyListSerialization.propertyList(
                from: profile.subdata(in: start.lowerBound..<end.upperBound), format: nil)) as? [String: Any]
        else { return nil }
        expires = plist["ExpirationDate"] as? Date
        created = plist["CreationDate"] as? Date
        devices = plist["ProvisionedDevices"] as? [String] ?? []
        certificates = plist["DeveloperCertificates"] as? [Data] ?? []
        entitlements = plist["Entitlements"] as? [String: Any] ?? [:]
    }
}
