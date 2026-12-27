//
//  ContentView.swift
//  ram 6itoon
//

import SwiftUI

struct ContentView: View {
    private enum Tab { case appIDs, install, settings }

    @State private var tab: Tab = .appIDs
    @ObservedObject private var install = InstallCenter.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $tab) {
            AppIDView(viewModel: AppIDViewModel())
                .tabItem {
                    Label("App IDs".loc, systemImage: "square.stack.3d.up.fill")
                }
                .tag(Tab.appIDs)
            InstallView { tab = .settings }
                .tabItem {
                    Label("Install".loc, systemImage: "square.and.arrow.down.fill")
                }
                .tag(Tab.install)
            SettingsView(viewModel: LoginViewModel())
                .tabItem {
                    Label("Settings".loc, systemImage: "gearshape.fill")
                }
                .tag(Tab.settings)
        }
        .tint(Theme.accent)
        .sheet(item: $install.job) { job in
            InstallSheet(job: job) { tab = .settings }
        }
        .alert(install.notice ?? "", isPresented: Binding(get: { install.notice != nil },
                                                          set: { if !$0 { install.notice = nil } })) {
            Button("OK".loc, role: .cancel) {}
        }
        .onOpenURL { url in
            tab = .install
            install.open(url)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: install.becameActive()
            case .background: install.wentAway()
            default: break
            }
        }
        .preferredColorScheme(.dark)
        .environmentObject(DataManager.shared.model)
    }
}

#Preview {
    ContentView()
}
