//
//  AnisetteDataHelper.swift
//  ram 6itoon
//
//  Based on FetchAnisetteDataOperation.swift from AltStore
//  (Riley Testut, © 2020). Client-info rules follow isideload / SideInstaller
//  (https://github.com/FrizzleM/SideInstaller), December 2026.
//

import Foundation
import CryptoKit
import StosSign_API
import StosSign_Auth
import StosSign_Common

final class AnisetteDataHelper
{
    var socket: URLSessionWebSocketTask?

    var url: URL?
    var startProvisioningURL: URL?
    var endProvisioningURL: URL?

    var clientInfo: String?
    var userAgent: String?

    var mdLu: String?
    var deviceId: String?

    /// Optional client-info override. Empty/nil means automatic.
    var customClientInfo: String?

    static var shared: AnisetteDataHelper = AnisetteDataHelper()

    var loggingFunc: ((String)->Void)?

    /// URLSession with sane timeouts; anisette servers can hang.
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    // MARK: - Client info

    /// What Apple currently lets through (Dec 2026). Since 2026-11-20 Apple's
    /// edge answers any client calling its OS "macOS" with HTTP 503; "Mac OS X"
    /// is the spelling its own frameworks send and still works.
    static let currentMacClientInfo = "<MacBookPro18,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    static let currentMacUserAgent = "AuthKit/1 (Macintosh; OS X 26.6) (com.apple.akd/1.0)"
    static let windowsClientInfo = "<PC> <Windows;6.2(0,0);9200> <com.apple.AuthKit/1 (com.apple.iTunes/12.12.4.1)>"
    static let akdUserAgent = "akd/1.0 CFNetwork/808.1.4"

    /// The stock client info of anisette-v3-server / omnisette. Servers that
    /// hand these out run Apple's Android ADI library.
    private static let stockClients = [
        "<MacBookPro13,2> <macOS;13.1;22C65>",
        "<MacBookPro15,1> <Mac OS X;10.15.2;19C57>",
    ]

    /// Picks the client info to tell Apple, given what the server advertises.
    static func clientInfoToUse(advertised: String, userAgent: String) -> (clientInfo: String, userAgent: String) {
        let client = advertised.trimmingCharacters(in: .whitespacesAndNewlines)
        if client.isEmpty || stockClients.contains(where: { client.hasPrefix($0) }) || client.contains("<Android;") {
            return (windowsClientInfo, akdUserAgent)
        }
        if let version = macVersion(of: client) {
            // Older than 10.13 → Apple answers -23782; any "macOS" → HTTP 503.
            if version < (10, 13) || client.contains("<macOS;") {
                return (currentMacClientInfo, currentMacUserAgent)
            }
        }
        let ua = userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        return (client, ua.isEmpty ? akdUserAgent : ua)
    }

    static func macVersion(of client: String) -> (Int, Int)? {
        var rest: Substring?
        for marker in ["<macOS;", "<Mac OS X;"] {
            if let range = client.range(of: marker) {
                rest = client[range.upperBound...]
                break
            }
        }
        guard let rest else { return nil }
        let version = rest.prefix { $0 != ";" && $0 != ">" }
        let parts = version.split(separator: ".").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard let first = parts.first, let major = first else { return nil }
        let minor = parts.count > 1 ? (parts[1] ?? 0) : 0
        return (major, minor)
    }

    // MARK: - Identity

    func resetClientInfo() {
        clientInfo = nil
        userAgent = nil
        mdLu = nil
        deviceId = nil
    }

    /// Forgets the provisioned adi.pb and the device identifier, so the next
    /// sign-in provisions from scratch.
    func resetADI() {
        Keychain.shared.adiPb = nil
        Keychain.shared.identifier = nil
        if let url {
            let group = AnisetteServers.identityGroup(of: url.absoluteString)
            Keychain.shared.saveIdentity(nil, adiPb: nil, group: group)
        }
        resetClientInfo()
    }

    /// Stashes the current identity under the old server's library and loads
    /// the one saved for the new server's library, if any.
    func switchIdentity(from oldURL: String, to newURL: String) {
        let oldGroup = AnisetteServers.identityGroup(of: oldURL)
        let newGroup = AnisetteServers.identityGroup(of: newURL)
        resetClientInfo()
        guard oldGroup != newGroup else { return }

        Keychain.shared.saveIdentity(Keychain.shared.identifier, adiPb: Keychain.shared.adiPb, group: oldGroup)
        let saved = Keychain.shared.loadIdentity(group: newGroup)
        Keychain.shared.identifier = saved.identifier
        Keychain.shared.adiPb = saved.adiPb
    }

    // MARK: - Entry point

    func getAnisetteData(refresh: Bool = false) async throws -> AnisetteData
    {
        guard let url else {
            throw "No Anisette Server Found!"
        }

        self.printOut("Anisette URL: \(url.absoluteString)")

        let ans : AnisetteData
        if let identifier = Keychain.shared.identifier,
           let adiPb = Keychain.shared.adiPb {
            ans = try await self.fetchAnisetteV3(identifier, adiPb)
        } else {
            ans = try await self.provision()
        }

        // Remember this identity for the server's library.
        Keychain.shared.saveIdentity(Keychain.shared.identifier, adiPb: Keychain.shared.adiPb,
                                     group: AnisetteServers.identityGroup(of: url.absoluteString))
        return ans
    }

    // MARK: - Server health

    struct ServerStatus: Sendable {
        let ok: Bool
        let latency: TimeInterval
        let clientInfo: String?
        let message: String?
    }

    /// Checks one server's `/v3/client_info`, for the server tester.
    static func check(server: String) async -> ServerStatus {
        guard let base = URL(string: AnisetteServers.normalized(server)) else {
            return ServerStatus(ok: false, latency: 0, clientInfo: nil, message: "Bad URL")
        }
        var request = URLRequest(url: base.appendingPathComponent("v3").appendingPathComponent("client_info"))
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let start = Date()
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let latency = Date().timeIntervalSince(start)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                return ServerStatus(ok: false, latency: latency, clientInfo: nil, message: "HTTP \(status)")
            }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let info = json?["client_info"] as? String
            return ServerStatus(ok: info != nil, latency: latency, clientInfo: info,
                                message: info == nil ? "Not an Anisette V3 server" : nil)
        } catch {
            return ServerStatus(ok: false, latency: Date().timeIntervalSince(start), clientInfo: nil,
                                message: (error as NSError).localizedDescription)
        }
    }

    // MARK: - COMMON

    /// Apple and StosSign expect this in UTC; StosSign parses it with
    /// ISO8601DateFormatter, so a local time with a "Z" would be off by the
    /// device's UTC offset (3:30 h in Iran), which makes sign-ins fail.
    private static func utcTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formatter.string(from: Date())
    }

    func extractAnisetteData(_ data: Data, _ response: HTTPURLResponse?, v3: Bool, retried: Bool = false) async throws -> AnisetteData {
        if let status = response?.statusCode, !(200..<300).contains(status) {
            let body = String(data: data, encoding: .utf8) ?? ""
            self.printOut("Anisette server answered HTTP \(status): \(body.prefix(300))")
            throw "The anisette server answered HTTP \(status). Try another server."
        }

        guard let raw = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            throw "Invalid anisette (the returned data may not be in JSON)"
        }
        // Values may be strings or numbers depending on the server.
        var json: [String: String] = [:]
        for (key, value) in raw {
            if let s = value as? String { json[key] = s }
            else if let n = value as? NSNumber { json[key] = n.stringValue }
        }

        if v3, json["result"] == "GetHeadersError" {
            let message = json["message"] ?? "no message"
            self.printOut("Error getting V3 headers: \(message)")
            if !retried, message.contains("-45061") || message.contains("adi_pb too large") {
                // The saved identity was made for another ADI library.
                self.printOut("Identity doesn't fit this server, provisioning a new one")
                Keychain.shared.adiPb = nil
                return try await provision()
            }
            throw message
        }

        var formattedJSON: [String: String] = ["deviceSerialNumber": "0"]
        if let machineID = json["X-Apple-I-MD-M"] { formattedJSON["machineID"] = machineID }
        if let oneTimePassword = json["X-Apple-I-MD"] { formattedJSON["oneTimePassword"] = oneTimePassword }
        if let routingInfo = json["X-Apple-I-MD-RINFO"] { formattedJSON["routingInfo"] = routingInfo }

        if v3 {
            guard let clientInfo, let mdLu, let deviceId else {
                throw "Client info is missing. Please try again."
            }
            formattedJSON["deviceDescription"] = clientInfo
            formattedJSON["localUserID"] = mdLu
            formattedJSON["deviceUniqueIdentifier"] = deviceId
            formattedJSON["date"] = Self.utcTimestamp()
            formattedJSON["locale"] = Locale.current.identifier
            formattedJSON["timeZone"] = TimeZone.current.abbreviation() ?? "UTC"
        } else {
            if let deviceDescription = json["X-MMe-Client-Info"] { formattedJSON["deviceDescription"] = deviceDescription }
            if let localUserID = json["X-Apple-I-MD-LU"] { formattedJSON["localUserID"] = localUserID }
            if let deviceUniqueIdentifier = json["X-Mme-Device-Id"] { formattedJSON["deviceUniqueIdentifier"] = deviceUniqueIdentifier }
            if let date = json["X-Apple-I-Client-Time"] { formattedJSON["date"] = date }
            if let locale = json["X-Apple-Locale"] { formattedJSON["locale"] = locale }
            if let timeZone = json["X-Apple-I-TimeZone"] { formattedJSON["timeZone"] = timeZone }
        }

        if let version = response?.value(forHTTPHeaderField: "Implementation-Version") {
            self.printOut("Implementation-Version: \(version)")
        }

        do {
            let jsonData = try JSONEncoder().encode(formattedJSON)
            let anisette = try JSONDecoder().decode(AnisetteData.self, from: jsonData)
            self.printOut("Anisette is valid (client time \(formattedJSON["date"] ?? "?"))")
            return anisette
        } catch {
            self.printOut("Anisette is invalid: \(error)")
            throw "Invalid anisette (the returned data may not have all the required fields)"
        }
    }

    // MARK: - V3: PROVISIONING

    func provision() async throws -> AnisetteData {
        try await fetchClientInfo()
        self.printOut("Getting provisioning URLs")
        var request = self.buildAppleRequest(url: URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup")!)
        request.httpMethod = "GET"
        let (data, response) = try await session.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, status == 503 {
            throw "Apple answered HTTP 503 (Service Temporarily Unavailable) for this client. Try another anisette server."
        }
        if
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? Dictionary<String, Dictionary<String, Any>>,
           let startProvisioningString = plist["urls"]?["midStartProvisioning"] as? String,
           let startProvisioningURL = URL(string: startProvisioningString),
           let endProvisioningString = plist["urls"]?["midFinishProvisioning"] as? String,
           let endProvisioningURL = URL(string: endProvisioningString) {
            self.startProvisioningURL = startProvisioningURL
            self.endProvisioningURL = endProvisioningURL
            self.printOut("Starting a provisioning session")
            return try await self.startProvisioningSession()
        } else {
            self.printOut("Apple didn't give valid URLs! Got response: \(String(data: data, encoding: .utf8)?.prefix(300) ?? "not utf8")")
            throw "Apple didn't give valid URLs. Please try again later"
        }
    }

    func startProvisioningSession() async throws -> AnisetteData {
        guard let url else { throw "No Anisette Server Found!" }
        let provisioningSessionURL = self.webSocketURL(from: url.appendingPathComponent("v3").appendingPathComponent("provisioning_session"))
        var wsRequest = URLRequest(url: provisioningSessionURL)
        wsRequest.timeoutInterval = 20
        let socket = session.webSocketTask(with: wsRequest)
        self.socket = socket
        socket.resume()
        try await self.receiveProvisioningMessages(from: socket)
        guard let identifier = Keychain.shared.identifier, let adiPb = Keychain.shared.adiPb else {
            throw "Provisioning finished without an identity. Please try again."
        }
        return try await self.fetchAnisetteV3(identifier, adiPb, retried: true)
    }

    private func receiveProvisioningMessages(from socket: URLSessionWebSocketTask) async throws {
        self.printOut("Connected")
        defer {
            socket.cancel(with: .normalClosure, reason: nil)
            if self.socket === socket {
                self.socket = nil
            }
        }

        while true {
            let message = try await socket.receive()
            switch message {
            case .string(let string):
                if try await handleProvisioningMessage(string, socket: socket) {
                    return
                }
            case .data(let data):
                if let string = String(data: data, encoding: .utf8),
                   try await handleProvisioningMessage(string, socket: socket) {
                    return
                }
            @unknown default:
                throw "The server sent an unknown WebSocket message"
            }
        }
    }

    private func handleProvisioningMessage(_ string: String, socket: URLSessionWebSocketTask) async throws -> Bool {
        guard let data = string.data(using: .utf8),
              let json = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            throw "The server didn't give valid JSON"
        }

        guard let result = json["result"] as? String else {
            self.printOut("The server didn't give us a result")
            throw "The server didn't give us a result"
        }

        self.printOut("Received result: \(result)")
        switch result {
        case "GiveIdentifier":
            guard let identifier = Keychain.shared.identifier else { throw "Missing identifier" }
            try await socket.sendJSON(["identifier": identifier])

        case "GiveStartProvisioningData":
            let spim = try await self.fetchStartProvisioningData()
            try await socket.sendJSON(["spim": spim])

        case "GiveEndProvisioningData":
            guard let cpim = json["cpim"] as? String else {
                throw "The server didn't give us a cpim"
            }
            let endProvisioningData = try await self.fetchEndProvisioningData(cpim: cpim)
            try await socket.sendJSON(endProvisioningData)

        case "ProvisioningSuccess":
            self.printOut("Provisioning succeeded!")
            guard let adiPb = json["adi_pb"] as? String else {
                throw "The server didn't give us an adi.pb file"
            }
            Keychain.shared.adiPb = adiPb
            return true

        default:
            if result.contains("Error") || result.contains("Invalid") || result == "ClosingPerRequest" || result == "Timeout" || result == "TextOnly" {
                self.printOut("Failing because of \(result)")
                let message = json["message"] as? String
                throw result + (message.map { ": " + $0 } ?? "")
            }
        }

        return false
    }

    private func fetchStartProvisioningData() async throws -> String {
        guard let startProvisioningURL else { throw "Missing provisioning URL" }
        let body = [
            "Header": [String: Any](),
            "Request": [String: Any](),
        ]
        var request = self.buildAppleRequest(url: startProvisioningURL)
        request.httpMethod = "POST"
        request.httpBody = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)

        let (data, _) = try await session.data(for: request)
        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? Dictionary<String, Dictionary<String, Any>>,
           let spim = plist["Response"]?["spim"] as? String {
            return spim
        } else {
            self.printOut("Apple didn't give valid start provisioning data! Got response: \(String(data: data, encoding: .utf8)?.prefix(300) ?? "not utf8")")
            throw "Apple didn't give valid start provisioning data. Please try again later"
        }
    }

    private func fetchEndProvisioningData(cpim: String) async throws -> [String: String] {
        guard let endProvisioningURL else { throw "Missing provisioning URL" }
        let body = [
            "Header": [String: Any](),
            "Request": [
                "cpim": cpim,
            ],
        ]
        var request = self.buildAppleRequest(url: endProvisioningURL)
        request.httpMethod = "POST"
        request.httpBody = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)

        let (data, _) = try await session.data(for: request)
        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? Dictionary<String, Dictionary<String, Any>>,
           let ptm = plist["Response"]?["ptm"] as? String,
           let tk = plist["Response"]?["tk"] as? String {
            return ["ptm": ptm, "tk": tk]
        } else {
            self.printOut("Apple didn't give valid end provisioning data! Got response: \(String(data: data, encoding: .utf8)?.prefix(300) ?? "not utf8")")
            throw "Apple didn't give valid end provisioning data. Please try again later"
        }
    }

    private func webSocketURL(from url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }

        switch components.scheme {
        case "https":
            components.scheme = "wss"
        case "http":
            components.scheme = "ws"
        default:
            break
        }

        return components.url ?? url
    }

    func buildAppleRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(self.clientInfo ?? Self.currentMacClientInfo, forHTTPHeaderField: "X-Mme-Client-Info")
        request.setValue(self.userAgent ?? Self.currentMacUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")

        if let mdLu { request.setValue(mdLu, forHTTPHeaderField: "X-Apple-I-MD-LU") }
        if let deviceId { request.setValue(deviceId, forHTTPHeaderField: "X-Mme-Device-Id") }

        request.setValue(Self.utcTimestamp(), forHTTPHeaderField: "X-Apple-I-Client-Time")
        request.setValue(Locale.current.identifier, forHTTPHeaderField: "X-Apple-Locale")
        request.setValue(TimeZone.current.abbreviation(), forHTTPHeaderField: "X-Apple-I-TimeZone")
        return request
    }

    // MARK: - V3: FETCHING

    func fetchClientInfo() async throws {
        if  self.clientInfo != nil &&
                self.userAgent != nil &&
                self.mdLu != nil &&
                self.deviceId != nil &&
                Keychain.shared.identifier != nil {
            return
        }
        guard let url else { throw "No Anisette Server Found!" }

        let clientInfoURL = url.appendingPathComponent("v3").appendingPathComponent("client_info")
        self.printOut("Fetching client_info from: \(clientInfoURL.absoluteString)")

        var advertised = ""
        var advertisedUA = ""
        do {
            let (data, response) = try await session.data(from: clientInfoURL)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status),
               let json = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
               let clientInfo = json["client_info"] as? String {
                advertised = clientInfo
                advertisedUA = json["user_agent"] as? String ?? ""
                self.printOut("Server advertises: \(clientInfo)")
            } else {
                self.printOut("Could not read the server's client_info (HTTP \(status))")
            }
        } catch {
            self.printOut("Failed to fetch client_info: \(error.localizedDescription)")
            throw "Couldn't reach the anisette server (\(error.localizedDescription)). Try another server."
        }

        let picked = Self.clientInfoToUse(advertised: advertised, userAgent: advertisedUA)
        self.clientInfo = picked.clientInfo
        self.userAgent = picked.userAgent

        if let custom = self.customClientInfo?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            self.printOut("Using custom client_info override")
            self.clientInfo = custom
        }

        self.printOut("Client-Info: \(self.clientInfo ?? "")")
        self.printOut("User-Agent: \(self.userAgent ?? "")")

        if Keychain.shared.identifier == nil {
            self.printOut("Generating identifier")
            var bytes = [UInt8](repeating: 0, count: 16)
            let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            guard status == errSecSuccess else {
                throw "Couldn't generate identifier"
            }
            Keychain.shared.identifier = Data(bytes).base64EncodedString()
        }

        guard let identifier = Keychain.shared.identifier,
              let decoded = Data(base64Encoded: identifier), decoded.count == 16 else {
            Keychain.shared.identifier = nil
            Keychain.shared.adiPb = nil
            throw "The saved anisette identifier is corrupted and was reset. Please try again."
        }
        self.mdLu = decoded.sha256().hexEncodedString()
        let uuid = decoded.withUnsafeBytes { raw -> UUID in
            var tuple: uuid_t = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
            withUnsafeMutableBytes(of: &tuple) { $0.copyMemory(from: raw) }
            return UUID(uuid: tuple)
        }
        self.deviceId = uuid.uuidString.uppercased()
    }

    func fetchAnisetteV3(_ identifier: String, _ adiPb: String, retried: Bool = false) async throws -> AnisetteData {
        try await fetchClientInfo()
        guard let url else { throw "No Anisette Server Found!" }
        self.printOut("Fetching anisette V3")
        var request = URLRequest(url: url.appendingPathComponent("v3").appendingPathComponent("get_headers"))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "identifier": identifier,
            "adi_pb": adiPb
        ], options: [])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request)

        return try await self.extractAnisetteData(data, response as? HTTPURLResponse, v3: true, retried: retried)
    }

    private func printOut(_ text: String?){
        let line = text ?? ""
        LogStore.shared.append(line)
        if let loggingFunc {
            loggingFunc(line)
        } else {
            print(line)
        }
    }
}

extension URLSessionWebSocketTask {
    func sendJSON(_ dictionary: [String: String]) async throws {
        let data = try JSONSerialization.data(withJSONObject: dictionary, options: [])
        try await self.send(.string(String(decoding: data, as: UTF8.self)))
    }
}

extension Data {
    func sha256() -> Data {
        Data(SHA256.hash(data: self))
    }

    func hexEncodedString() -> String {
        return self.map { String(format: "%02hhX", $0) }.joined()
    }
}
