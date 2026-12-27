//
//  DeviceLink.swift
//  InstallKit
//
//  The connection to this iPhone, over the engine in ../engine.
//

import Foundation
import RamKit

/// A failure of the engine. `code` names the kind, `message` is technical.
public struct EngineError: LocalizedError, Decodable {
    public let code: String
    public let message: String

    public var errorDescription: String? { message }

    /// Takes over the text a call returned. Nil means the call succeeded.
    init?(_ text: UnsafeMutablePointer<CChar>?) {
        guard let text else { return nil }
        let string = take(text)
        if let decoded = try? JSONDecoder().decode(EngineError.self, from: Data(string.utf8)) {
            self = decoded
        } else {
            code = "internal"
            message = string
        }
    }
}

/// Copies a text of the engine and gives the original back.
func take(_ text: UnsafeMutablePointer<CChar>?) -> String {
    guard let text else { return "" }
    defer { rk_string_free(text) }
    return String(cString: text)
}

/// The records in a pairing file.
public struct PairingKind: OptionSet, Sendable {
    public let rawValue: Int32
    public init(rawValue: Int32) { self.rawValue = rawValue }
    /// Made by a computer. Connects without a VPN.
    public static let lockdown = PairingKind(rawValue: 1)
    /// Made by a computer or, on iOS 27, by the iPhone itself. Needs the
    /// loopback VPN.
    public static let remote = PairingKind(rawValue: 2)

    public init(of file: Data) {
        rawValue = file.withUnsafeBytes { rk_pairing_kind($0.bindMemory(to: UInt8.self).baseAddress, file.count) }
    }
}

/// What this iPhone can be reached over right now.
public struct NetworkState: Decodable, Equatable, Sendable {
    /// Addresses on Wi-Fi or Personal Hotspot.
    public let own: [String]
    /// The loopback VPN's address, while one is on.
    public let vpn: String?
    /// Seconds since a WireGuard loopback tunnel last sent something here.
    public let vpnIdle: Int?

    public static let none = NetworkState(own: [], vpn: nil, vpnIdle: nil)

    public static func current() -> NetworkState {
        (try? JSONDecoder().decode(NetworkState.self, from: Data(take(rk_network()).utf8))) ?? .none
    }
}

/// The far end of the WireGuard loopback tunnel. See engine/src/loopback.rs.
public enum Loopback {
    public static func start() throws {
        if let error = EngineError(rk_loopback_start()) { throw error }
    }

    public static func stop() { rk_loopback_stop() }

    /// What the WireGuard app imports: SideStore's tunnel, whose keys are
    /// public because it carries nothing but this iPhone's own packets.
    public static let configuration = """
    [Interface]
    PrivateKey = AIIeeUDvk3NeAFJ9BWCQvPJize/9WZibMnGJ/0rt5k4=
    Address = 10.7.0.10/24

    [Peer]
    PublicKey = kHDoekeYhBvfW9a9UQ+UCmpbG423eejTjcjW+DT+JF0=
    AllowedIPs = 10.7.0.1/32
    Endpoint = 127.0.0.1:51820

    """
}

public struct DeviceInfo: Decodable, Sendable {
    public let udid: String?
    public let model: String?
    public let version: String?
    /// "direct" or "vpn".
    public let route: String
}

public struct DeviceApp: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let version: String
}

/// A tunnel to this iPhone. Its calls run one after another.
public final class DeviceLink: @unchecked Sendable {
    public enum Stage: String, Sendable { case upload, install }

    private let handle: OpaquePointer
    private let queue = DispatchQueue(label: "com.6itoon.installkit.device", qos: .userInitiated)
    public let info: DeviceInfo

    private init(handle: OpaquePointer, info: DeviceInfo) {
        self.handle = handle
        self.info = info
    }

    deinit { rk_device_free(handle) }

    /// Blocks for as long as the attempts take, off the caller's thread.
    public static func connect(pairingFile: Data) async throws -> DeviceLink {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    var handle: OpaquePointer?
                    let failure = pairingFile.withUnsafeBytes {
                        rk_connect($0.bindMemory(to: UInt8.self).baseAddress, pairingFile.count, &handle)
                    }
                    if let error = EngineError(failure) { throw error }
                    guard let handle else { throw EngineError(code: "internal", message: "no device") }
                    do {
                        var text: UnsafeMutablePointer<CChar>?
                        if let error = EngineError(rk_device_info(handle, &text)) { throw error }
                        let info = try JSONDecoder().decode(DeviceInfo.self, from: Data(take(text).utf8))
                        return DeviceLink(handle: handle, info: info)
                    } catch {
                        rk_device_free(handle)
                        throw error
                    }
                })
            }
        }
    }

    private func run<T>(_ work: @escaping (OpaquePointer) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in continuation.resume(with: Result { try work(handle) }) }
        }
    }

    private final class Report {
        let send: (Stage, Double) -> Void
        init(_ send: @escaping (Stage, Double) -> Void) { self.send = send }
    }

    /// `progress` is called on a background thread.
    public func install(ipa: URL, bundleID: String, progress: @escaping (Stage, Double) -> Void) async throws {
        try await run { handle in
            let report = Report(progress)
            let failure = withExtendedLifetime(report) {
                rk_install(handle, ipa.path, bundleID, { context, name, fraction in
                    guard let context, let name, let stage = Stage(rawValue: String(cString: name)) else { return }
                    Unmanaged<Report>.fromOpaque(context).takeUnretainedValue().send(stage, fraction)
                }, Unmanaged.passUnretained(report).toOpaque())
            }
            if let error = EngineError(failure) { throw error }
        }
    }

    public func install(profile: Data) async throws {
        try await run { handle in
            let failure = profile.withUnsafeBytes {
                rk_install_profile(handle, $0.bindMemory(to: UInt8.self).baseAddress, profile.count)
            }
            if let error = EngineError(failure) { throw error }
        }
    }

    public func userApps() async throws -> [DeviceApp] {
        try await run { handle in
            var text: UnsafeMutablePointer<CChar>?
            if let error = EngineError(rk_user_apps(handle, &text)) { throw error }
            return try JSONDecoder().decode([DeviceApp].self, from: Data(take(text).utf8))
        }
    }

    /// Writes a file into the Documents folder of an app that shares it.
    public func place(_ data: Data, named name: String, inDocumentsOf bundleID: String) async throws {
        try await run { handle in
            let failure = data.withUnsafeBytes {
                rk_place_file(handle, bundleID, name, $0.bindMemory(to: UInt8.self).baseAddress, data.count)
            }
            if let error = EngineError(failure) { throw error }
        }
    }

    public func uninstall(bundleID: String) async throws {
        try await run { handle in
            if let error = EngineError(rk_uninstall(handle, bundleID)) { throw error }
        }
    }
}

extension EngineError {
    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}
