//
//  Catalog.swift
//  ram 6itoon
//
//  The apps in the Install tab's menu, and where each one's newest .ipa is.
//

import Foundation
import SwiftUI
import UIKit

enum CatalogApp: String, CaseIterable, Identifiable {
    case sideStore, liveContainer, madeira, altStore

    enum Channel: String, CaseIterable, Identifiable {
        case stable, nightly
        var id: String { rawValue }
        var title: String { self == .stable ? "Stable".loc : "Nightly".loc }
    }

    var id: String { rawValue }

    var name: String {
        switch self {
        case .sideStore: return "SideStore"
        case .liveContainer: return "LiveContainer + SideStore"
        case .madeira: return "Madeira"
        case .altStore: return "AltStore"
        }
    }

    var detail: String {
        switch self {
        case .sideStore: return "Installs and refreshes apps on its own".loc
        case .liveContainer: return "Runs many apps in one, past the limit of three".loc
        case .madeira: return "Windows games on the iPhone".loc
        case .altStore: return "Needs AltServer on a computer to refresh".loc
        }
    }

    var channels: [Channel] {
        switch self {
        case .sideStore, .liveContainer: return Channel.allCases
        case .madeira, .altStore: return [.stable]
        }
    }

    /// Asked for only when the app is about to be installed.
    func download(_ channel: Channel) async throws -> URL {
        switch self {
        case .sideStore:
            return Self.gitHub("SideStore/SideStore", channel, "SideStore.ipa")
        case .liveContainer:
            return Self.gitHub("LiveContainer/LiveContainer", channel, "LiveContainer+SideStore.ipa")
        case .madeira:
            // The file is named after the release, which is where "latest" leads.
            let page = URL(string: "https://github.com/willfaust/Madeira/releases/latest")!
            var request = URLRequest(url: page, timeoutInterval: 25)
            request.httpMethod = "HEAD"
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let tag = response.url?.lastPathComponent, tag != "latest", tag.contains(where: \.isNumber) else {
                throw "The newest version couldn't be found. Try again later.".loc
            }
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            return URL(string: "https://github.com/willfaust/Madeira/releases/download/\(tag)/Madeira-\(version).ipa")!
        case .altStore:
            let source = try await SourceStore.fetch("https://apps.altstore.io")
            guard let app = source.apps.first(where: { $0.bundleID == "com.rileytestut.AltStore" }) else {
                throw "The newest version couldn't be found. Try again later.".loc
            }
            return app.download
        }
    }

    private static func gitHub(_ repository: String, _ channel: Channel, _ file: String) -> URL {
        let folder = channel == .stable ? "latest/download" : "download/nightly"
        return URL(string: "https://github.com/\(repository)/releases/\(folder)/\(file)")!
    }

    fileprivate func iconURL() async -> URL? {
        switch self {
        case .sideStore:
            return URL(string: "https://raw.githubusercontent.com/SideStore/SideStore/develop/AltStore/Resources/Icons.xcassets/AppIcon.appiconset/180.png")
        case .liveContainer:
            return URL(string: "https://raw.githubusercontent.com/LiveContainer/LiveContainer/main/screenshots/AppIcon1024.png")
        case .madeira:
            return URL(string: "https://raw.githubusercontent.com/willfaust/Madeira/main/app/Madeira/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png")
        case .altStore:
            return try? await SourceStore.fetch("https://apps.altstore.io").apps
                .first { $0.bundleID == "com.rileytestut.AltStore" }?.icon
        }
    }
}

/// The menu's icons. A menu draws only images that are ready, at their own
/// size, so they're fetched once, made small and round-cornered, and kept.
@MainActor
final class CatalogIcons: ObservableObject {
    static let shared = CatalogIcons()

    @Published private(set) var images: [CatalogApp: UIImage] = [:]
    private var loading = false

    private static func file(of app: CatalogApp) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("catalog-\(app.rawValue).png")
    }

    func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        for app in CatalogApp.allCases where images[app] == nil {
            if let data = try? Data(contentsOf: Self.file(of: app)), let image = UIImage(data: data, scale: 3) {
                images[app] = image
                continue
            }
            guard let url = await app.iconURL(),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data), let small = Self.icon(from: image) else { continue }
            images[app] = small
            try? small.pngData()?.write(to: Self.file(of: app))
        }
    }

    /// 40 points, the size of the row in the card as well.
    static func icon(from image: UIImage, side: CGFloat = 40) -> UIImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            UIBezierPath(roundedRect: rect, cornerRadius: side * 0.225).addClip()
            image.draw(in: rect)
        }.withRenderingMode(.alwaysOriginal)
    }
}
