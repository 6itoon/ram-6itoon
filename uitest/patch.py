# Adds test hooks to a throwaway copy of the app (never on main).
def edit(p,pairs):
    s=open(p).read()
    for a,b in pairs:
        assert s.count(a)==1,(p,s.count(a),a[:80]); s=s.replace(a,b)
    open(p,'w').write(s)
g='GetMoreRam/'
open(g+'Mock.swift','w').write('''
import Foundation
import StosSign_API
import StosSign_Auth
import StosSign_Common
enum Mock {
    static var on = false
    static var deleted = Set<String>()
    static var added: [String] = []
    static var account: Account { try! JSONDecoder().decode(Account.self, from: Data(#"{"email":"mock@test.dev","personId":1,"dsFirstName":"Mock","dsLastName":"User"}"#.utf8)) }
    static var session: AppleAPISession {
        AppleAPISession(dsid: "1", authToken: "t", anisetteData: AnisetteData(machineID: "m", oneTimePassword: "o", localUserID: "l", routingInfo: 1, deviceUniqueIdentifier: "d", deviceSerialNumber: "0", deviceDescription: "x", date: Date(), locale: .current, timeZone: .current))
    }
    static var teams: [Team] { [Team(name: "Mock Free", identifier: "AB12CD34EF", type: .free, account: account), Team(name: "Mock Org", identifier: "ZZ12CD34EF", type: .organization, account: account)] }
    static var listing: AppIDListing {
        func item(_ n: String, _ id: String, _ b: String, _ h: Double, _ f: [String] = []) -> PortalAppID {
            PortalAppID(appID: AppID(name: n, identifier: id, bundleIdentifier: b, expirationDate: Date().addingTimeInterval(h * 3600), features: [:]), enabledFeatures: f)
        }
        let all = [item("Dolphin", "ID1", "me.oatmealdome.dolphin.AB12CD34EF", 150), item("XC com test delta", "ID2", "com.test.delta.AB12CD34EF", 5),
                   item("OldApp", "ID3", "com.test.old.AB12CD34EF", -3), item("UTM", "ID4", "com.utmapp.UTM.AB12CD34EF", 60, ["INCREASED_MEMORY_LIMIT"]), item("Fifth", "ID5", "com.test.fifth.AB12CD34EF", 60)]
        let extra = added.map { item($0, $0, $0, 160) }
        return AppIDListing(items: extra + all.filter { !deleted.contains($0.appID.identifier) }, maxQuantity: 10, availableQuantity: 6)
    }
    static func log(_ s: String) {
        let url = URL(fileURLWithPath: "/tmp/shots/app.log")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data((s + "\\n").utf8)); try? h.close() }
        else { try? Data((s + "\\n").utf8).write(to: url) }
    }
}
''')
edit(g+'LoginViewModel.swift',[
('        try await AppleSignIn.signIn(appleID: appleID','''        if appleID == "mock@test.dev" {
            Mock.on = true
            try await Task.sleep(nanoseconds: 1_000_000_000)
            let code: String? = await withCheckedContinuation { c in self.prepareForVerification { c.resume(returning: $0) } }
            Mock.log("MOCK code=\\(code ?? "nil")")
            guard code == "123456" else { throw AppleAPIError.incorrectVerificationCode }
            return (Mock.account, Mock.session)
        }
        return try await AppleSignIn.signIn(appleID: appleID'''),
('        do {\n            return try await AppleAPI.shared.fetchTeamsForAccount','        if Mock.on { return Mock.teams }\n        do {\n            return try await AppleAPI.shared.fetchTeamsForAccount'),
])
edit(g+'PortalAPI.swift',[
('        let response = try await post("ios/listAppIds','        if Mock.on { try await Task.sleep(nanoseconds: 800_000_000); return Mock.listing }\n        let response = try await post("ios/listAppIds'),
('        let response = try await post("ios/deleteAppId','        if Mock.on { try await Task.sleep(nanoseconds: 500_000_000); Mock.deleted.insert(appID.identifier); return }\n        let response = try await post("ios/deleteAppId'),
('        let entry: [String: Any] = [','''        if Mock.on {
            try await Task.sleep(nanoseconds: 700_000_000)
            if capability == "INCREASED_DEBUGGING_MEMORY_LIMIT" {
                throw failure(in: ["errors": [["code": "ENTITY_ERROR", "detail": "MOCK not available for this team", "status": "409"]]])
            }
            return
        }
        let entry: [String: Any] = ['''),
])
edit(g+'Shared.swift',[('        guard let session, Date()','        if Mock.on { return }\n        guard let session, Date()')])
edit(g+'LogStore.swift',[('        let entry = Entry(date: Date(), text: clean)','        Mock.log("LOG " + clean)\n        let entry = Entry(date: Date(), text: clean)')])
edit(g+'GetMoreRamApp.swift',[('    init() {\n','''    init() {
        Thread.detachNewThread {
            func used() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
            var before = used()
            while true {
                Thread.sleep(forTimeInterval: 10)
                let now = used(); var load = [0.0, 0.0, 0.0]; getloadavg(&load, 3)
                Mock.log("CPU \\(Int((now - before) * 10))% load \\(Int(load[0]))"); before = now
            }
        }
        Thread.detachNewThread {
            var stuck = false
            while true {
                let s = DispatchSemaphore(value: 0); let t = Date()
                DispatchQueue.main.async { s.signal() }
                if s.wait(timeout: .now() + 4) == .timedOut {
                    Mock.log("HANG starts"); FileManager.default.createFile(atPath: "/tmp/shots/hang.flag", contents: nil); stuck = true; s.wait()
                }
                if stuck { Mock.log("HANG over after \\(Int(Date().timeIntervalSince(t))) s"); stuck = false }
                Thread.sleep(forTimeInterval: 1)
            }
        }
        if ProcessInfo.processInfo.environment["RESET"] == "1" {
            UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
            Keychain.shared.removeAllIdentities()
            Keychain.shared.appleIDPassword = nil
            Keychain.shared.appleIDEmailAddress = nil
            Keychain.shared.setInstallData(nil, for: "pairing")
            Keychain.shared.setInstallData(nil, for: "identity.AB12CD34EF")
            if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                try? FileManager.default.removeItem(at: support.appendingPathComponent("Install"))
            }
        }
        if let server = ProcessInfo.processInfo.environment["SERVER"] {
            UserDefaults.standard.set(server, forKey: "AnisetteServer")
            UserDefaults.standard.set(ProcessInfo.processInfo.environment["MIGRATED"] == "1", forKey: "MigratedLillq2026_12")
        }
''')])

# Drawing the animated background on a Mac without a GPU starves the tests.
edit(g+'Theme.swift',[('paused: reduceMotion || scenePhase != .active','paused: ProcessInfo.processInfo.environment["STILL"] == "1" || reduceMotion || scenePhase != .active')])

# Installing: the portal and the iPhone are stand-ins, everything between is real.
i=g+'Install/'
open(i+'MockLink.swift','w').write('''
import Foundation
import InstallKit
final class MockLink: @unchecked Sendable {
    let info = try! JSONDecoder().decode(DeviceInfo.self, from: Data(#"{"udid":"00008140-MOCK","model":"iPhone17,3","version":"27.3.1","route":"vpn"}"#.utf8))
    static var apps: Set<String> = []
    func install(ipa: URL, bundleID: String, progress: @escaping (DeviceLink.Stage, Double) -> Void) async throws {
        try? FileManager.default.removeItem(atPath: "/tmp/shots/signed-\\(bundleID).ipa")
        try FileManager.default.copyItem(atPath: ipa.path, toPath: "/tmp/shots/signed-\\(bundleID).ipa")
        for step in 0...5 { progress(.upload, Double(step) / 5); try await Task.sleep(nanoseconds: 250_000_000) }
        for step in 0...5 { progress(.install, Double(step) / 5); try await Task.sleep(nanoseconds: 250_000_000) }
        Self.apps.insert(bundleID)
    }
    func install(profile: Data) async throws { Mock.log("MOCK profile \\(profile.count)") }
    func userApps() async throws -> [DeviceApp] {
        try JSONDecoder().decode([DeviceApp].self, from: JSONSerialization.data(withJSONObject: Self.apps.map { ["id": $0, "name": $0, "version": "1"] }))
    }
    func place(_ data: Data, named name: String, inDocumentsOf bundleID: String) async throws { Mock.log("MOCK place \\(name) \\(data.count) in \\(bundleID)") }
    func uninstall(bundleID: String) async throws { Self.apps.remove(bundleID) }
}
''')
edit(i+'InstallCenter.swift',[
('func connect() async throws -> DeviceLink {','func connect() async throws -> MockLink {'),
('            let link: DeviceLink\n','            let link: MockLink\n'),
('                link = try await DeviceLink.connect(pairingFile: pairingFile)\n            } catch let error as','                if ProcessInfo.processInfo.environment["REALLINK"] == "1" { _ = try await DeviceLink.connect(pairingFile: pairingFile) }\n                try await Task.sleep(nanoseconds: 700_000_000)\n                link = MockLink()\n            } catch let error as'),
('                link = try await DeviceLink.connect(pairingFile: pairingFile)\n            }\n','                link = MockLink()\n            }\n'),
])
P=i+'PortalAPI+Install.swift'
edit(P,[
('        let listed = try await post("ios/listDevices','        if Mock.on { return }\n        let listed = try await post("ios/listDevices'),
('        var request = URLRequest(url: AppleAPI.shared.v1URL.appendingPathComponent("certificates"))\n        request.httpMethod = "GET"','        if Mock.on { return [PortalCertificate(id: "C1", name: "iPhone Developer: Mock", machineName: "SideStore", serial: "000A1B2C3D", content: nil)] }\n        var request = URLRequest(url: AppleAPI.shared.v1URL.appendingPathComponent("certificates"))\n        request.httpMethod = "GET"'),
('        let response = try await post("ios/submitDevelopmentCSR','        if Mock.on { precondition(csr.contains("BEGIN CERTIFICATE REQUEST")); throw CertificateLimitError(message: "MOCK 7460") }\n        let response = try await post("ios/submitDevelopmentCSR'),
('        let response = try await post("ios/addAppId','        if Mock.on { Mock.added.append(bundleID); Mock.log("MOCK addAppID \\(bundleID) \\(sanitized(name, fallback: "App"))"); return AppID(name: name, identifier: bundleID, bundleIdentifier: bundleID, expirationDate: nil, features: [:]) }\n        let response = try await post("ios/addAppId'),
('        let listed = try await post("ios/listApplicationGroups','        if Mock.on { Mock.log("MOCK groups \\(groups) -> \\(appID.bundleIdentifier)"); return }\n        let listed = try await post("ios/listApplicationGroups'),
('        let response = try await post("ios/downloadTeam','        if Mock.on { return PortalProfile(identifier: "P", data: try Data(contentsOf: URL(fileURLWithPath: "/tmp/assets/\\(appID.bundleIdentifier).mobileprovision")), expires: nil) }\n        let response = try await post("ios/downloadTeam'),
])

edit(i+'SelfPairing.swift',[('        if #available(iOS 27, *) { return true }\n        return false','        return ProcessInfo.processInfo.environment["NOSELF"] != "1"')])
edit(i+'InstallJob.swift',[('over device: DeviceLink)','over device: MockLink)')])
edit(i+'InstallView.swift',[('        .task { await icons.load() }\n','        .task { await icons.load(); Mock.log("ICONS \\(icons.images.keys.map(\\.rawValue).sorted())") }\n        .task {\n            guard ProcessInfo.processInfo.environment["CATALOG"] == "1" else { return }\n            for app in CatalogApp.allCases { for channel in app.channels {\n                do {\n                    let url = try await app.download(channel)\n                    var r = URLRequest(url: url); r.httpMethod = "HEAD"\n                    let (_, a) = try await URLSession.shared.data(for: r)\n                    Mock.log("CATALOG \\(app.rawValue) \\(channel.rawValue) \\((a as? HTTPURLResponse)?.statusCode ?? 0) \\(a.expectedContentLength) \\(url)")\n                } catch { Mock.log("CATALOG \\(app.rawValue) \\(channel.rawValue) FAILED \\(error)") }\n            } }\n        }\n')])
