//
//  AppSources.swift
//  ram 6itoon
//
//  App sources in the AltStore format, the JSON SideStore and AltStore read.
//

import Foundation
import SwiftUI

/// Reads what it can: an entry a source got wrong is left out, not fatal.
struct AppSource {
    struct App: Identifiable, Equatable {
        let bundleID: String
        let name: String
        let developer: String?
        let subtitle: String?
        let about: String?
        let icon: URL?
        let version: String
        let date: Date?
        let size: Int?
        let minimumOS: String?
        let download: URL

        var id: String { bundleID }
    }

    let name: String
    let apps: [App]

    init(_ data: Data) throws {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entries = root["apps"] as? [[String: Any]] else {
            throw "This link isn't an app source.".loc
        }
        name = root["name"] as? String ?? ""
        var seen: Set<String> = []
        apps = entries.compactMap(Self.app).filter { seen.insert($0.bundleID).inserted }
    }

    private static func app(_ entry: [String: Any]) -> App? {
        guard let bundleID = text(entry["bundleIdentifier"]), let name = text(entry["name"]) else { return nil }
        // Newest first by convention. Older sources describe one version in
        // the app itself.
        let versions = entry["versions"] as? [[String: Any]] ?? []
        let usable = versions.first { runs(on: text($0["minOSVersion"])) && link($0["downloadURL"]) != nil }
            ?? versions.first { link($0["downloadURL"]) != nil } ?? entry
        guard let download = link(usable["downloadURL"]) ?? link(entry["downloadURL"]) else { return nil }
        return App(bundleID: bundleID, name: name, developer: text(entry["developerName"]),
                   subtitle: text(entry["subtitle"]), about: text(entry["localizedDescription"]),
                   icon: link(entry["iconURL"]), version: text(usable["version"]) ?? "",
                   date: (text(usable["date"]) ?? text(entry["versionDate"])).flatMap(date),
                   size: (usable["size"] as? NSNumber ?? entry["size"] as? NSNumber)?.intValue,
                   minimumOS: text(usable["minOSVersion"]), download: download)
    }

    private static func text(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func link(_ value: Any?) -> URL? {
        guard let url = text(value).flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme?.lowercased()) else {
            return nil
        }
        return url
    }

    static func runs(on minimum: String?) -> Bool {
        guard let minimum else { return true }
        let parts = minimum.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: parts[0], minorVersion: parts[1], patchVersion: parts[2]))
    }

    static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds],
                                                      [.withFullDate]] {
            formatter.formatOptions = options
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}

@MainActor
final class SourceStore: ObservableObject {
    enum State {
        case loading
        case loaded(AppSource)
        case failed(String)
    }

    struct Suggestion: Identifiable {
        let name: String
        let link: String
        var id: String { link }
    }

    /// Always there, first.
    static let own = "https://raw.githubusercontent.com/6itoon/ram-6itoon/main/source.json"

    /// Official sources of apps that gain from more memory, or of the
    /// sideloading apps themselves. All on SideStore's list of trusted ones.
    static let suggestions: [Suggestion] = [
        Suggestion(name: "SideStore Team Picks", link: "https://community-apps.sidestore.io/sidecommunity.json"),
        Suggestion(name: "LiveContainer", link: "https://github.com/LiveContainer/LiveContainer/releases/download/1.0/apps.json"),
        Suggestion(name: "UTM", link: "https://alt.getutm.app"),
        Suggestion(name: "Provenance", link: "https://provenance-emu.com/apps.json"),
    ]

    @AppStorage("InstallSources") private var saved = ""
    @Published private(set) var states: [String: State] = [:]
    private var loadedAt: [String: Date] = [:]

    var links: [String] { [Self.own] + added }
    private var added: [String] { saved.split(separator: "\n").map(String.init) }
    var openSuggestions: [Suggestion] { Self.suggestions.filter { !links.contains($0.link) } }

    struct Entry: Identifiable {
        let app: AppSource.App
        let source: String
        let link: String
        var id: String { link + "|" + app.bundleID }
    }

    var entries: [Entry] {
        links.flatMap { link -> [Entry] in
            guard case .loaded(let source)? = states[link] else { return [] }
            return source.apps.map { Entry(app: $0, source: name(of: link), link: link) }
        }
    }

    func name(of link: String) -> String {
        if case .loaded(let source)? = states[link], !source.name.isEmpty { return source.name }
        return Self.suggestions.first { $0.link == link }?.name ?? URL(string: link)?.host ?? link
    }

    func loadAll(force: Bool = false) async {
        await withTaskGroup(of: Void.self) { group in
            for link in links { group.addTask { await self.load(link, force: force) } }
        }
    }

    private func load(_ link: String, force: Bool) async {
        if !force, case .loaded? = states[link], Date().timeIntervalSince(loadedAt[link] ?? .distantPast) < 900 { return }
        if case .loading? = states[link] { return }
        // Keep showing what's there while it reloads.
        let previous = states[link]
        if previous == nil { states[link] = .loading }
        do {
            states[link] = .loaded(try await Self.fetch(link))
            loadedAt[link] = Date()
        } catch {
            if case .loaded? = previous { return }
            // Left the page before it answered: load again next time.
            states[link] = Task.isCancelled ? nil : .failed(error.localizedDescription)
        }
    }

    private static func fetch(_ link: String) async throws -> AppSource {
        guard let url = URL(string: link) else { throw "This link isn't an app source.".loc }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, status >= 400 {
            throw "The source answered HTTP %d.".localizeWithFormat(status)
        }
        return try await Task.detached { try AppSource(data) }.value
    }

    /// Adds a source once it has loaded. Throws a readable message.
    func add(_ text: String) async throws {
        var link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // "sidestore://source?url=…" links are what many sites offer.
        if let parts = URLComponents(string: link), parts.host?.lowercased() == "source",
           let inner = parts.queryItems?.first(where: { $0.name == "url" })?.value { link = inner }
        if !link.contains("://") { link = "https://" + link }
        guard let url = URL(string: link), ["https", "http"].contains(url.scheme?.lowercased()), url.host != nil else {
            throw "This link isn't an app source.".loc
        }
        guard !links.contains(link) else { throw "This source is already on the list.".loc }
        let source = try await Self.fetch(link)
        guard !links.contains(link) else { return }
        saved = (added + [link]).joined(separator: "\n")
        states[link] = .loaded(source)
        loadedAt[link] = Date()
    }

    func remove(_ link: String) {
        saved = added.filter { $0 != link }.joined(separator: "\n")
        states[link] = nil
        loadedAt[link] = nil
    }
}
