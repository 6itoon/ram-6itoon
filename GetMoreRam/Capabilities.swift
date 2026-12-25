//
//  Capabilities.swift
//  ram 6itoon
//
//  The App ID capabilities this app can add. Ids are Apple's; the list follows
//  SideInstaller's EntitlementsView (memory capabilities free Apple IDs get).
//

import SwiftUI

struct Capability: Identifiable, Hashable {
    /// Apple's capability id, e.g. `INCREASED_MEMORY_LIMIT`.
    let id: String
    let name: String
    let detail: String
    let systemImage: String
    let tint: Color

    static let increasedMemory = Capability(
        id: "INCREASED_MEMORY_LIMIT",
        name: "Increased Memory Limit",
        detail: "Lets the app use more RAM before iOS closes it. Helps games, emulators and editors.",
        systemImage: "memorychip.fill",
        tint: .green)

    static let extendedVirtualAddressing = Capability(
        id: "EXTENDED_VIRTUAL_ADDRESSING",
        name: "Extended Virtual Addressing",
        detail: "A larger address space. Emulators such as Dolphin, UTM and MeloNX need it.",
        systemImage: "square.stack.3d.up.fill",
        tint: Color(red: 0.35, green: 0.62, blue: 1.0))

    static let increasedDebuggingMemory = Capability(
        id: "INCREASED_DEBUGGING_MEMORY_LIMIT",
        name: "Increased Debugging Memory Limit",
        detail: "Even more memory while the app runs with a debugger attached (JIT).",
        systemImage: "ant.fill",
        tint: .orange)

    static let all: [Capability] = [.increasedMemory, .extendedVirtualAddressing, .increasedDebuggingMemory]

    /// Selected by default.
    static let defaultIDs: [String] = [increasedMemory.id, extendedVirtualAddressing.id]

    static func named(_ id: String) -> Capability? { all.first { $0.id == id } }

    var localizedName: String { name.loc }
    var localizedDetail: String { detail.loc }
}
