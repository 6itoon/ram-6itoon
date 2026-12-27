//
//  InstallView.swift
//  ram 6itoon
//
//  The Install tab: what's needed, where apps come from, what's installed.
//

import InstallKit
import SwiftUI
import UIKit

struct InstallView: View {
    @EnvironmentObject private var sharedModel: SharedModel
    @ObservedObject private var center = InstallCenter.shared
    @ObservedObject private var icons = CatalogIcons.shared
    @StateObject private var sources = SourceStore()
    /// Switches to the Settings tab, where signing in lives.
    var openSettings: () -> Void

    /// A `CatalogApp`, or anything else for the person's own file.
    @AppStorage("InstallChoice") private var choice = CatalogApp.sideStore.rawValue
    @AppStorage("InstallChannel") private var channel = CatalogApp.Channel.stable
    // The keys `InstallJob` reads.
    @AppStorage("InstallAddMemory") private var addsMemory = true
    @AppStorage("InstallKeepExtensions") private var keepsExtensions = false

    @State private var importing = false
    @State private var link = ""
    @State private var setup: SetupPage?
    @State private var showsSources = false
    @State private var alert: String?
    @State private var removal: InstalledRecord?
    /// Nil until it's opened or closed by hand: open while something's missing.
    @State private var showsAdvanced: Bool?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    header.cascadeItem(0)
                    chooserCard.cascadeItem(1)
                    installButton.cascadeItem(2)
                    advancedCard.cascadeItem(3)
                    if !center.records.isEmpty { installedCard.cascadeItem(4) }
                    appsCard.cascadeItem(5)
                    noteCard.cascadeItem(6)
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await sources.loadAll(force: true) }
            .background(AppBackground())
            .statusBarFade()
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showsSources) {
                SourcesView(sources: sources)
            }
        }
        .task { await icons.load() }
        .task { await sources.loadAll() }
        .documentPicker(isPresented: $importing) { url in
            Task { await center.openPackage(at: url) }
        }
        .sheet(item: $setup) { SetupView(page: $0) }
        .alert("Something went wrong".loc, isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            Button("OK".loc, role: .cancel) {}
        } message: {
            Text(alert ?? "")
        }
        .confirmationDialog("Remove this app?".loc,
                            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                            titleVisibility: .visible, presenting: removal) { record in
            Button("Remove from iPhone".loc, role: .destructive) {
                run { try await center.uninstall(record) }
            }
            Button("Only take it off this list".loc) { center.forget(record.id) }
            Button("Cancel".loc, role: .cancel) {}
        } message: { record in
            Text("%@ and everything saved in it will be deleted from this iPhone.".localizeWithFormat(record.name))
        }
    }

    // MARK: Header

    private var isReady: Bool { signedIn && center.canConnect }

    private var header: some View {
        BrandHeader(icon: "square.and.arrow.down.fill", title: "Install Apps".loc) {
            HStack(spacing: 8) {
                Circle()
                    .fill(isReady ? Color.green : .orange)
                    .frame(width: 8, height: 8)
                Text(verbatim: "\(UIDevice.current.model) · iOS \(UIDevice.current.systemVersion)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(isReady ? "Ready to install".loc : "Something is missing".loc)
        }
    }

    // MARK: What to install

    private var chosen: CatalogApp? { CatalogApp(rawValue: choice) }

    private var chooserCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle(title: "Install".loc, systemImage: "square.and.arrow.down")
                Menu {
                    Picker("Install".loc, selection: $choice) {
                        ForEach(CatalogApp.allCases) { app in
                            Label {
                                Text(verbatim: app.name)
                            } icon: {
                                icon(of: app)
                            }
                            .tag(app.rawValue)
                        }
                        Label("Your own .ipa".loc, systemImage: "app.dashed").tag("custom")
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    HStack(spacing: 14) {
                        if let chosen {
                            icon(of: chosen).frame(width: 40, height: 40)
                        } else {
                            AppIcon(size: 40)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(chosen?.name ?? "Your own .ipa".loc)
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text(chosen?.detail ?? "From Files, or a link under Advanced".loc)
                                .font(.caption)
                                .foregroundStyle(Color.white.opacity(0.6))
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.accent2)
                    }
                    .contentShape(Rectangle())
                }
                if let chosen, chosen.channels.count > 1 {
                    Picker("Version".loc, selection: $channel) {
                        ForEach(chosen.channels) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
        }
        .animation(.smooth, value: choice)
    }

    private func icon(of app: CatalogApp) -> Image {
        icons.images[app].map { Image(uiImage: $0) } ?? Image(systemName: "app.dashed")
    }

    private var installButton: some View {
        Button {
            Haptics.tap()
            guard let chosen else {
                importing = true
                return
            }
            let job = InstallJob(chosen, channel: chosen.channels.contains(channel) ? channel : .stable)
            center.begin(job)
            if center.job === job { job.start() }
        } label: {
            if let chosen {
                Label("Install %@".localizeWithFormat(chosen.name), systemImage: "square.and.arrow.down")
            } else {
                Label("Choose an .ipa File".loc, systemImage: "folder.fill")
            }
        }
        .buttonStyle(PrimaryButtonStyle())
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
                Haptics.success()
            } catch {
                Haptics.error()
                alert = InstallProblem(error).errorDescription
            }
        }
    }

    // MARK: What's needed

    private var signedIn: Bool { sharedModel.session != nil && sharedModel.team != nil }

    private var advancedCard: some View {
        let isOpen = showsAdvanced ?? !isReady
        return PanelCard {
            VStack(alignment: .leading, spacing: 16) {
                Button {
                    withAnimation(.smooth) { showsAdvanced = !isOpen }
                } label: {
                    HStack(spacing: 12) {
                        SectionTitle(title: "Advanced".loc, systemImage: "slider.horizontal.3")
                        Spacer(minLength: 8)
                        Image(systemName: isReady ? "checkmark.circle" : "exclamationmark.circle")
                            .foregroundStyle(isReady ? .green : .orange)
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(isReady ? "Ready to install".loc : "Something is missing".loc)

                if isOpen {
                    NeedRow(done: signedIn, title: "Apple ID".loc,
                            detail: signedIn ? sharedModel.team?.name ?? "" : "Sign in on the Settings tab.".loc,
                            action: openSettings)
                    NeedRow(done: !center.pairing.isEmpty, title: "Pairing".loc, detail: pairingDetail) { setup = .pairing }
                    NeedRow(done: center.canConnect, title: "Connection".loc, detail: connectionDetail) { setup = .connection }
                    NeedRow(done: hasCertificate, optional: true, title: "Certificate".loc,
                            detail: hasCertificate ? "This app has a certificate.".loc : "Made, or taken from SideStore, when installing.".loc) {
                        setup = .certificate
                    }
                    Divider().overlay(Color.white.opacity(0.08))
                    InstallOptions(addsMemory: $addsMemory, keepsExtensions: $keepsExtensions)
                    Divider().overlay(Color.white.opacity(0.08))
                    linkField
                }
            }
        }
    }

    private var hasCertificate: Bool {
        sharedModel.team.flatMap { center.identity(for: $0.identifier) } != nil
    }

    private var pairingDetail: String {
        guard center.pairing.isEmpty else { return "This iPhone is paired with the app.".loc }
        return SelfPairing.isSupported ? "Pair this iPhone from Settings; no computer or file needed.".loc
            : "SideStore can hand over its own.".loc
    }

    private var connectionDetail: String {
        if center.canConnect {
            return center.pairing.contains(.lockdown) && !center.network.own.isEmpty
                ? "Straight to this iPhone, no VPN needed".loc : "Through the loopback VPN".loc
        }
        if center.pairing.isEmpty { return "Checked once the iPhone is paired.".loc }
        return center.pairing.contains(.remote) ? "Turn on the loopback VPN.".loc
            : "Join a Wi-Fi network or turn on Personal Hotspot.".loc
    }

    // MARK: A link

    private var linkField: some View {
        HStack(spacing: 10) {
            TextField("Or paste a link to an .ipa".loc, text: $link)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(openLink)
                .fieldBackground()
            Button(action: openLink) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title)
                    .foregroundStyle(Theme.brand)
            }
            .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityLabel("Download".loc)
        }
    }

    private func openLink() {
        var text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else {
            alert = "That doesn't look like a link.".loc
            return
        }
        link = ""
        center.begin(InstallJob(link: url, name: url.deletingPathExtension().lastPathComponent, iconURL: nil))
    }

    // MARK: Installed

    private var installedCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(title: "Installed by this app".loc, systemImage: "checkmark.seal.fill")
                ForEach(center.records) { record in
                    InstalledRow(record: record, busy: center.busy.contains(record.id)) {
                        run { try await center.refresh(record) }
                    } remove: {
                        removal = record
                    }
                }
                Text("With a free Apple ID an app runs for seven days. Refresh it before then to keep it.".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Apps from sources

    private var appsCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionTitle(title: "Apps".loc, systemImage: "square.grid.2x2.fill")
                    Spacer()
                    Button {
                        showsSources = true
                    } label: {
                        Label("Sources".loc, systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                let entries = sources.entries
                if entries.isEmpty {
                    HStack(spacing: 10) {
                        if case .loading? = sources.states[SourceStore.own] { ProgressView() }
                        Text("Add a source to see its apps here.".loc)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(entries.prefix(6)) { SourceRow(entry: $0) }
                if entries.count > 6 {
                    NavigationLink {
                        AppListView(sources: sources)
                    } label: {
                        Label("All %d Apps".localizeWithFormat(entries.count), systemImage: "list.bullet")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
    }

    private var noteCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Free Apple IDs: three apps at a time and ten new App IDs a week, counted together with SideStore. Your pairing file and certificate stay on this iPhone.".loc)
            Text("Modelled on SideInstaller by FrizzleM. Built on idevice by jkcoxson and zsign by zhlynn.".loc)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
    }
}

// MARK: - Options

/// What the page and the install sheet both offer.
struct InstallOptions: View {
    @Binding var addsMemory: Bool
    @Binding var keepsExtensions: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle(isOn: $addsMemory) {
                label("Add more RAM".loc, "Turns on the capabilities chosen on the App IDs tab while installing.".loc)
            }
            Toggle(isOn: $keepsExtensions) {
                label("Keep app extensions".loc, "Widgets, keyboards and share sheets. Each uses one of the week's App IDs.".loc)
            }
        }
        .tint(Theme.accent)
    }

    private func label(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Rows

private struct NeedRow: View {
    var done: Bool
    /// Nothing has to be done about it.
    var optional = false
    var title: String
    var detail: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                IconBadge(systemImage: done ? "checkmark" : optional ? "minus" : "exclamationmark",
                          tint: done ? .green : optional ? .gray : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// An app icon: from a link, an image, or a stand-in.
struct AppIcon: View {
    var url: URL?
    var image: UIImage?
    var size: CGFloat = 48

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        ZStack {
                            Rectangle().fill(.white.opacity(0.08))
                            Image(systemName: "app.dashed")
                                .font(.system(size: size * 0.42))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
        .accessibilityHidden(true)
    }
}

private struct InstalledRow: View {
    var record: InstalledRecord
    var busy: Bool
    var refresh: () -> Void
    var remove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            AppIcon(image: record.hasIcon ? UIImage(contentsOfFile: InstallCenter.iconFile(of: record.id).path) : nil)
            VStack(alignment: .leading, spacing: 3) {
                Text(record.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                TimelineView(.everyMinute) { _ in
                    Text(ExpiryFormat.remaining(until: record.expires) ?? record.version)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ExpiryFormat.color(until: record.expires))
                }
            }
            Spacer(minLength: 8)
            if busy {
                ProgressView()
            } else {
                Button("Refresh".loc, action: refresh)
                    .font(.caption.weight(.bold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                Button(role: .destructive, action: remove) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove".loc)
            }
        }
    }
}

struct SourceRow: View {
    var entry: SourceStore.Entry

    var body: some View {
        HStack(spacing: 12) {
            AppIcon(url: entry.app.icon)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.app.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(entry.app.subtitle ?? entry.app.developer ?? entry.source)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(details)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Get".loc) {
                Haptics.tap()
                InstallCenter.shared.begin(InstallJob(link: entry.app.download, name: entry.app.name, iconURL: entry.app.icon))
            }
            .font(.subheadline.weight(.bold))
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .accessibilityLabel("Get %@".localizeWithFormat(entry.app.name))
        }
    }

    private var details: String {
        var parts = [entry.app.version]
        if let size = entry.app.size, size > 0 { parts.append(Int64(size).formatted(.byteCount(style: .file))) }
        if !AppSource.runs(on: entry.app.minimumOS), let minimum = entry.app.minimumOS { parts.append("iOS \(minimum)+") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

// MARK: - All apps

struct AppListView: View {
    @ObservedObject var sources: SourceStore
    @State private var search = ""

    private var found: [SourceStore.Entry] {
        let text = search.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return sources.entries }
        return sources.entries.filter {
            $0.app.name.localizedStandardContains(text) || $0.app.developer?.localizedStandardContains(text) == true
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                ForEach(found) { SourceRow(entry: $0) }
                if found.isEmpty { ContentUnavailableView.search(text: search) }
            }
            .padding(20)
        }
        .searchable(text: $search)
        .background(AppBackground())
        .navigationTitle("Apps".loc)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}

// MARK: - Sources

struct SourcesView: View {
    @ObservedObject var sources: SourceStore
    @State private var link = ""
    @State private var adding: String?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                PanelCard {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionTitle(title: "Add a source".loc, systemImage: "link")
                        TextField("https://…/source.json", text: $link)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit { add(link) }
                            .fieldBackground()
                            .environment(\.layoutDirection, .leftToRight)
                        Button {
                            add(link)
                        } label: {
                            HStack(spacing: 10) {
                                if adding != nil { ProgressView().tint(.white) } else { Image(systemName: "plus") }
                                Text("Add".loc)
                            }
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty || adding != nil)
                        if let error {
                            Text(error).font(.footnote).foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if !sources.openSuggestions.isEmpty {
                    PanelCard {
                        VStack(alignment: .leading, spacing: 14) {
                            SectionTitle(title: "Suggested".loc, systemImage: "star.fill")
                            ForEach(sources.openSuggestions) { suggestion in
                                HStack(spacing: 12) {
                                    IconBadge(systemImage: "shippingbox.fill")
                                    Text(suggestion.name).font(.subheadline.weight(.semibold))
                                    Spacer(minLength: 8)
                                    if adding == suggestion.link {
                                        ProgressView()
                                    } else {
                                        Button("Add".loc) { add(suggestion.link) }
                                            .font(.subheadline.weight(.bold))
                                            .buttonStyle(.bordered)
                                            .buttonBorderShape(.capsule)
                                            .disabled(adding != nil)
                                    }
                                }
                            }
                        }
                    }
                }

                PanelCard {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionTitle(title: "Your sources".loc, systemImage: "tray.full.fill")
                        ForEach(sources.links, id: \.self) { row($0) }
                    }
                }
            }
            .padding(20)
        }
        .background(AppBackground())
        .navigationTitle("Sources".loc)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    private func row(_ link: String) -> some View {
        HStack(spacing: 12) {
            IconBadge(systemImage: "shippingbox.fill", tint: .green)
            VStack(alignment: .leading, spacing: 2) {
                Text(sources.name(of: link)).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(status(of: link)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            if link != SourceStore.own {
                Button(role: .destructive) {
                    withAnimation { sources.remove(link) }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove".loc)
            }
        }
    }

    private func status(of link: String) -> String {
        switch sources.states[link] {
        case .loaded(let source): return "Apps: %d".localizeWithFormat(source.apps.count)
        case .failed(let message): return message
        case .loading, nil: return "Loading…".loc
        }
    }

    private func add(_ text: String) {
        guard adding == nil, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        adding = text
        error = nil
        Task {
            do {
                try await sources.add(text)
                if link == text { link = "" }
                Haptics.success()
            } catch {
                self.error = error.localizedDescription
                Haptics.error()
            }
            adding = nil
        }
    }
}
