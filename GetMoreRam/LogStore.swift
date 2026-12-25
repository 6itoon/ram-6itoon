//
//  LogStore.swift
//  ram 6itoon
//
//  A small in-memory log, shown in Settings › Logs and shareable. Personal
//  details are redacted before they are stored (idea from SideInstaller's
//  LogRedactor).
//

import Foundation
import SwiftUI
import UIKit

final class LogStore: ObservableObject {
    static let shared = LogStore()

    struct Entry: Identifiable {
        let id = UUID()
        let date: Date
        let text: String
    }

    @Published private(set) var entries: [Entry] = []
    private let limit = 600

    func append(_ text: String) {
        let clean = LogRedactor.redact(text)
        let entry = Entry(date: Date(), text: clean)
        DispatchQueue.main.async {
            self.entries.append(entry)
            if self.entries.count > self.limit {
                self.entries.removeFirst(self.entries.count - self.limit)
            }
        }
    }

    func clear() {
        DispatchQueue.main.async { self.entries.removeAll() }
    }

    var exportText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        var lines = ["ram 6itoon \(version) — iOS \(UIDevice.current.systemVersion)", ""]
        lines += entries.map { "[\(formatter.string(from: $0.date))] \($0.text)" }
        return lines.joined(separator: "\n")
    }
}

enum LogRedactor {
    private static let patterns: [(NSRegularExpression, String)] = {
        let raw: [(String, NSRegularExpression.Options, String)] = [
            // e-mail addresses
            (#"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, .caseInsensitive, "<email>"),
            // one-time passwords / machine IDs / adi.pb blobs (long base64)
            (#"[A-Za-z0-9+/]{40,}={0,2}"#, [], "<redacted>"),
            // device / user identifiers (long hex)
            (#"\b[0-9A-F]{32,}\b"#, .caseInsensitive, "<id>"),
            // Apple team IDs, which end SideStore's bundle IDs
            (#"\b(?=[A-Z]*[0-9])(?=[0-9]*[A-Z])[A-Z0-9]{10}\b"#, [], "<team>"),
        ]
        return raw.compactMap { pattern, options, replacement in
            (try? NSRegularExpression(pattern: pattern, options: options)).map { ($0, replacement) }
        }
    }()

    static func redact(_ text: String) -> String {
        var result = text
        for (regex, replacement) in patterns {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: replacement)
        }
        return result
    }
}
