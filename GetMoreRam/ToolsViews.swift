//
//  ToolsViews.swift
//  ram 6itoon
//
//  Server tester and log viewer.
//

import SwiftUI
import UIKit

// MARK: - Server tester

struct ServerTesterView: View {
    @EnvironmentObject private var sharedModel: SharedModel
    @Environment(\.dismiss) private var dismiss

    @State private var results: [String: AnisetteDataHelper.ServerStatus] = [:]
    @State private var isTesting = false
    @State private var pendingURL: String?

    private var servers: [AnisetteServerOption] {
        var list = presetAnisetteServers.filter { !$0.isCustom }
        let current = AnisetteServers.normalized(sharedModel.anisetteServerURL)
        if !list.contains(where: { AnisetteServers.normalized($0.url) == current }) {
            list.insert(.init(name: "Custom".loc, url: current, library: .unknown), at: 0)
        }
        return list
    }

    /// Best working server: recommended kind first, then lowest latency.
    private var best: AnisetteServerOption? {
        servers
            .filter { $0.library.isRecommended && results[$0.url]?.ok == true }
            .min { (results[$0.url]?.latency ?? .infinity) < (results[$1.url]?.latency ?? .infinity) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Button {
                        Task { await runTests() }
                    } label: {
                        HStack(spacing: 10) {
                            if isTesting {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "speedometer")
                            }
                            Text(isTesting ? "Testing…".loc : "Test All".loc)
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(isTesting)

                    if let best, !isTesting {
                        CalloutCard(tint: .green) {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("Fastest recommended: %@".localizeWithFormat(best.name), systemImage: "hare.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.green)
                                if AnisetteServers.normalized(best.url) != AnisetteServers.normalized(sharedModel.anisetteServerURL) {
                                    Button {
                                        choose(best.url)
                                    } label: {
                                        Label("Use This Server".loc, systemImage: "checkmark")
                                    }
                                    .buttonStyle(SecondaryButtonStyle(tint: .green))
                                }
                            }
                        }
                    }

                    PanelCard {
                        VStack(alignment: .leading, spacing: 0) {
                            SectionTitle(title: "Servers".loc, systemImage: "server.rack")
                                .padding(.bottom, 14)
                            ForEach(Array(servers.enumerated()), id: \.element.id) { index, server in
                                if index > 0 {
                                    Divider().overlay(Color.white.opacity(0.08))
                                }
                                row(server)
                            }
                        }
                    }

                    Text("A server that answers isn't guaranteed to sign in; Apple currently accepts Mac ADI servers.".loc)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(20)
                .animation(.smooth, value: isTesting)
            }
            .background(AppBackground())
            .navigationTitle("Test Servers".loc)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done".loc) { dismiss() }
                }
            }
            .task { await runTests() }
            .confirmationDialog("Change server?".loc,
                                isPresented: Binding(get: { pendingURL != nil }, set: { if !$0 { pendingURL = nil } }),
                                titleVisibility: .visible, presenting: pendingURL) { url in
                Button("Change and sign out".loc, role: .destructive) {
                    sharedModel.applyAnisetteServer(url)
                    Haptics.success()
                }
                Button("Cancel".loc, role: .cancel) {}
            } message: { _ in
                Text("Your sign-in belongs to the current kind of server. After this change you need to sign in again.".loc)
            }
        }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
    }

    private func choose(_ url: String) {
        if sharedModel.changingServerSignsOut(url) {
            pendingURL = url
        } else {
            sharedModel.applyAnisetteServer(url)
            Haptics.success()
        }
    }

    @ViewBuilder
    private func row(_ server: AnisetteServerOption) -> some View {
        let isCurrent = AnisetteServers.normalized(server.url) == AnisetteServers.normalized(sharedModel.anisetteServerURL)
        Button {
            choose(server.url)
        } label: {
            HStack(spacing: 12) {
                statusIcon(for: server)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(server.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if isCurrent {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(Theme.accent2)
                        }
                    }
                    Text(server.library.label + (results[server.url]?.message.map { " · " + $0 } ?? ""))
                        .font(.caption)
                        .foregroundStyle(server.library.tint)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let status = results[server.url], status.ok {
                    Text("\(Int(status.latency * 1000)) ms")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(latencyColor(status.latency))
                }
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func statusIcon(for server: AnisetteServerOption) -> some View {
        if let status = results[server.url] {
            IconBadge(systemImage: status.ok ? "checkmark" : "xmark",
                      tint: status.ok ? .green : .red)
        } else if isTesting {
            ProgressView()
                .frame(width: 34, height: 34)
        } else {
            IconBadge(systemImage: "questionmark", tint: .gray)
        }
    }

    private func latencyColor(_ latency: TimeInterval) -> Color {
        switch latency {
        case ..<0.6: return .green
        case ..<1.5: return .yellow
        default: return .orange
        }
    }

    private func runTests() async {
        guard !isTesting else { return }
        isTesting = true
        results = [:]
        await withTaskGroup(of: (String, AnisetteDataHelper.ServerStatus).self) { group in
            for server in servers {
                let url = server.url
                group.addTask { (url, await AnisetteDataHelper.check(server: url)) }
            }
            for await (url, status) in group {
                results[url] = status
            }
        }
        isTesting = false
    }
}

// MARK: - Licenses

/// The licence texts of the libraries inside the app.
struct LicensesView: View {
    private let text = Bundle.main.url(forResource: "Licenses", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        ScrollView {
            Text(verbatim: text)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
        }
        .environment(\.layoutDirection, .leftToRight)
        .background(AppBackground())
        .navigationTitle("Licenses".loc)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}

// MARK: - Logs

struct LogsView: View {
    @ObservedObject private var store = LogStore.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if store.entries.isEmpty {
                    PanelCard {
                        VStack(spacing: 10) {
                            Image(systemName: "doc.text")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(Theme.brand)
                            Text("No logs yet".loc)
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    }
                } else {
                    PanelCard {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(store.entries) { entry in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(entry.date, format: .dateTime.hour().minute().second())
                                        .foregroundStyle(.tertiary)
                                    Text(entry.text)
                                        .foregroundStyle(color(for: entry.text))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .font(.system(.caption2, design: .monospaced))
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(AppBackground())
        .navigationTitle("Logs".loc)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: store.exportText) {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(store.entries.isEmpty)
                Button {
                    UIPasteboard.general.string = store.exportText
                    Haptics.tap()
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .disabled(store.entries.isEmpty)
                Button(role: .destructive) {
                    store.clear()
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(store.entries.isEmpty)
            }
        }
    }

    private func color(for text: String) -> Color {
        let t = text.lowercased()
        if t.contains("error") || t.contains("fail") || t.contains("invalid") { return .red.opacity(0.9) }
        if t.contains("success") || t.contains("valid") || t.contains("enabled") { return .green.opacity(0.9) }
        return .secondary
    }
}
