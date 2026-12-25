//
//  PortalAPI.swift
//  ram 6itoon
//
//  Developer-portal calls made through StosSign's request functions, but with
//  the answer read here. StosSign's own wrappers drop Apple's explanation
//  ("bad server response") and the App ID quota, and both are needed.
//

import Foundation
import StosSign_API
import StosSign_Auth
import StosSign_Common

struct PortalAppID {
    let appID: AppID
    /// Raw names of the features Apple reports as enabled.
    let enabledFeatures: [String]
}

struct AppIDListing {
    let items: [PortalAppID]
    /// How many App IDs the team may have, if Apple says.
    let maxQuantity: Int?
    /// How many can still be made, if Apple says.
    let availableQuantity: Int?
}

enum PortalAPI {
    static func listAppIDs(team: Team, session: AppleAPISession) async throws -> AppIDListing {
        let response = try await post("ios/listAppIds.action", parameters: nil, team: team, session: session)
        guard let array = response["appIds"] as? [[String: Any]] else {
            throw failure(in: response)
        }
        let items = array.compactMap { dictionary -> PortalAppID? in
            guard let appID = AppID(responseDictionary: dictionary) else { return nil }
            return PortalAppID(appID: appID, enabledFeatures: dictionary["enabledFeatures"] as? [String] ?? [])
        }
        return AppIDListing(items: items,
                            maxQuantity: integer(response["maxQuantity"]),
                            availableQuantity: integer(response["availableQuantity"]))
    }

    static func deleteAppID(_ appID: AppID, team: Team, session: AppleAPISession) async throws {
        let response = try await post("ios/deleteAppId.action", parameters: ["appIdId": appID.identifier],
                                      team: team, session: session)
        guard let code = integer(response["resultCode"]) else { throw failure(in: response) }
        // 9100: it's already gone, which is what was asked for.
        guard code == 0 || code == 9100 else { throw failure(in: response) }
    }

    /// Turns one capability on. Throws Apple's own explanation if it refuses.
    static func enable(_ capability: String, on appID: AppID, team: Team, session: AppleAPISession) async throws {
        let entry: [String: Any] = [
            "type": "bundleIdCapabilities",
            "attributes": ["enabled": true, "settings": [Any]()] as [String: Any],
            "relationships": ["capability": ["data": ["type": "capabilities", "id": capability]]]
        ]
        let attributes: [String: Any] = [
            "identifier": appID.bundleIdentifier,
            "teamId": team.identifier,
            "seedId": team.identifier,
            "bundleType": "bundle",
            "name": appID.name,
            "hasExclusiveManagedCapabilities": false
        ]
        let resource: [String: Any] = [
            "type": "bundleIds",
            "id": appID.identifier,
            "attributes": attributes,
            "relationships": ["bundleIdCapabilities": ["data": [entry]]]
        ]
        let url = AppleAPI.shared.v1URL.appendingPathComponent("bundleIds").appendingPathComponent(appID.identifier)

        let response: [String: Any]
        do {
            response = try await AppleAPI.shared.sendEditRequest(requestURL: url, body: ["data": resource],
                                                                 session: session, json: true, appendClientId: false)
        } catch {
            throw readable(error)
        }
        guard response["data"] is [String: Any] else { throw failure(in: response) }
    }

    // MARK: Helpers

    private static func post(_ path: String, parameters: [String: String]?, team: Team, session: AppleAPISession) async throws -> [String: Any] {
        do {
            return try await AppleAPI.shared.sendRequestWithURL(
                requestURL: AppleAPI.shared.qhURL.appendingPathComponent(path),
                additionalParameters: parameters, session: session, team: team)
        } catch {
            throw readable(error)
        }
    }

    private static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    /// The most specific message in one of Apple's error answers.
    private static func failure(in response: [String: Any]) -> Error {
        // developerservices v1 (JSON:API)
        if let errors = response["errors"] as? [[String: Any]], !errors.isEmpty {
            let lines = errors.map { error -> String in
                let text = error["detail"] as? String ?? error["title"] as? String ?? "Unknown error"
                let code = error["code"] as? String ?? error["status"] as? String
                return code.map { "\(text) (\($0))" } ?? text
            }
            return lines.joined(separator: "\n")
        }
        // developerservices QH65B2 (plist)
        let text = response["userString"] as? String ?? response["resultString"] as? String ?? response["error"] as? String
        let code = integer(response["resultCode"]).map(String.init)
        switch (text, code) {
        case let (text?, code?): return "\(text) (\(code))"
        case let (text?, nil): return text
        case let (nil, code?): return "Apple answered with error %@.".localizeWithFormat(code)
        case (nil, nil): return "Apple sent an answer this app doesn't understand. Try again in a minute.".loc
        }
    }

    /// A body that isn't a plist / JSON (an HTML error page, or nothing)
    /// surfaces as a parser error that tells the user nothing.
    private static func readable(_ error: Error) -> Error {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            return "Apple sent an answer this app doesn't understand. Try again in a minute.".loc
        }
        return error
    }
}
