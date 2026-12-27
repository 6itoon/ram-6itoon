import XCTest

final class RamTests: XCTestCase {
    var app: XCUIApplication!
    var n = 0

    override func setUp() { continueAfterFailure = true }

    func launch(_ lang: String = "en", _ locale: String = "en_US", env: [String: String] = [:]) {
        app = XCUIApplication(bundleIdentifier: "com.aigch.getMoreRam")
        app.launchArguments = ["-AppleLanguages", "(\(lang))", "-AppleLocale", locale]
        app.launchEnvironment = env.merging(["RESET": "1", "STILL": self.name.contains("test1") ? "0" : "1"]) { a, _ in a }
        app.launch()
        sleep(2)
    }
    func shot(_ name: String) {
        n += 1
        let t = self.name.components(separatedBy: " ").last!.replacingOccurrences(of: "]", with: "")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/shots/\(t)-\(String(format: "%02d", n))-\(name).png"))
    }
    func note(_ s: String) { print("NOTE \(s)") }
    @discardableResult func check(_ ok: Bool, _ what: String) -> Bool {
        print("\(ok ? "PASS" : "FAIL") \(what)")
        if !ok { shot("FAIL"); XCTFail(what) }
        return ok
    }
    func tab(_ i: Int) { app.tabBars.buttons.element(boundBy: i).tap(); sleep(1) }
    func reach(_ e: XCUIElement, up: Bool = true) {
        var k = 0
        while !(e.exists && e.isHittable) && k < 12 { if up { app.swipeUp(velocity: .slow) } else { app.swipeDown(velocity: .slow) }; k += 1 }
    }
    func button(_ s: String) -> XCUIElement { app.buttons[s].firstMatch }
    func text(_ s: String) -> XCUIElement { app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", s)).firstMatch }

    func login(_ signIn: String, _ cont: String, _ verify: String, code: String) {
        tab(2)
        button(signIn).tap()
        let id = app.textFields["name@example.com"].firstMatch
        check(id.waitForExistence(timeout: 5), "login sheet opens")
        id.tap(); id.typeText("mock@test.dev")
        let pw = app.secureTextFields.firstMatch; pw.tap(); sleep(2); pw.typeText("pw"); sleep(1)
        note("password field: \(String(describing: pw.value))")
        shot("login")
        button(cont).tap()
        let c = app.textFields["000000"].firstMatch
        check(c.waitForExistence(timeout: 8), "code field appears")
        c.tap(); sleep(2); c.typeText(code)
        shot("code")
        button(verify).tap()
    }

    func test1_EmptyLoginShowsError() {
        launch(); shot("home"); tab(2); shot("settings")
        button("Sign in").tap(); sleep(1)
        button("Continue").tap()
        check(app.alerts.firstMatch.waitForExistence(timeout: 5), "error alert is visible on the login sheet")
        shot("alert")
        app.alerts.buttons["OK"].tap(); sleep(1)
        button("Cancel").tap(); sleep(1)
        check(button("Sign in").isHittable, "sheet closes")
    }

    func test2_FullFlow() {
        launch()
        login("Sign in", "Continue", "Verify", code: "111111")
        check(app.alerts.firstMatch.waitForExistence(timeout: 5), "wrong code shows an alert"); shot("wrongcode")
        app.alerts.buttons["OK"].tap(); sleep(1)
        button("Continue").tap()
        let c = app.textFields["000000"].firstMatch
        check(c.waitForExistence(timeout: 8), "second try asks for a code again")
        c.tap(); c.typeText("۱۲۳۴۵۶"); shot("persiandigits")
        button("Verify").tap()
        check(text("Mock Org").waitForExistence(timeout: 8), "team picker opens after the login sheet"); shot("teams")
        text("Mock Free").tap(); sleep(2); shot("signedin")
        check(text("AB12CD34EF").exists, "team shown in settings")
        tab(0)
        check(text("Dolphin").waitForExistence(timeout: 6), "App IDs loaded after sign-in"); shot("list")
        check(text("of 10 left").exists, "quota card")
        check(app.staticTexts["delta"].exists, "fallback name isn't the team id")
        // detail with one refused capability
        let row = app.staticTexts["Dolphin"].firstMatch; reach(row); shot("list2"); row.tap(); sleep(1); shot("detail")
        let dbg = button("Increased Debugging Memory Limit")
        let dbg2 = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Debugging'")).firstMatch
        (dbg.exists ? dbg : dbg2).tap()
        reach(button("Add Selected Capabilities")); button("Add Selected Capabilities").tap()
        check(text("MOCK not available").waitForExistence(timeout: 12), "Apple's refusal reason is shown"); shot("partial")
        reach(dbg2, up: false); dbg2.tap()
        // sign out with the detail open
        tab(2); shot("beforeSignOut"); reach(button("Sign Out")); button("Sign Out").tap(); sleep(1); tab(0); shot("afterSignOut")
        check(text("Sign in from Settings first").exists, "detail page closes on sign-out")
    }

    func test3_BatchDelete() {
        launch()
        login("Sign in", "Continue", "Verify", code: "123456")
        check(text("Mock Free").waitForExistence(timeout: 8), "team picker"); text("Mock Free").tap(); sleep(2); tab(0)
        check(text("of 10 left").waitForExistence(timeout: 6), "loaded")
        reach(button("Enable All")); button("Enable All").tap(); sleep(1); shot("enableall")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Enable for'")).firstMatch.tap()
        sleep(1); shot("progress")
        check(text("All App IDs now have").waitForExistence(timeout: 20), "batch success"); shot("batchdone")
        let del = app.buttons.matching(NSPredicate(format: "label CONTAINS 'expired'")).firstMatch
        reach(del, up: false); del.tap(); sleep(1); shot("deleteexpired")
        app.buttons.matching(NSPredicate(format: "label MATCHES 'Delete [0-9]+ App IDs'")).firstMatch.tap()
        check(text("Expired App IDs deleted").waitForExistence(timeout: 8), "expired deleted"); shot("deleted")
        let row = app.staticTexts["Fifth"].firstMatch; reach(row); row.press(forDuration: 1.3); sleep(1); shot("context")
        button("Delete App ID").tap(); sleep(1); shot("contextconfirm")
        app.buttons["Delete"].firstMatch.tap()
        check(text("Deleted com.test.fifth").waitForExistence(timeout: 8), "context delete"); shot("afterdelete")
        let u = app.staticTexts["UTM"].firstMatch; reach(u); u.tap(); sleep(1)
        reach(button("Delete App ID")); button("Delete App ID").tap(); sleep(1); app.buttons["Delete"].firstMatch.tap(); sleep(3); shot("detaildelete")
        check(!app.staticTexts["UTM"].exists, "deleted from detail, list updated")
        app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast); sleep(3); shot("pulled")
        check(!text("Couldn't load").exists, "pull to refresh has no error")
        // change server while signed in
        tab(2)
        let menu = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Anisette Server'")).firstMatch
        reach(menu); menu.tap(); sleep(1); shot("servermenu")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'jkcoxson ·'")).firstMatch.tap()
        check(button("Change and sign out").waitForExistence(timeout: 4), "asks before changing server"); shot("askserver")
        button("Change and sign out").tap(); sleep(1); shot("serverchanged")
        reach(button("Sign in again"), up: false)
        check(button("Sign in again").exists, "signed out after server change")
    }

    func test4_CustomServerAndReminders() {
        launch(); tab(2)
        let menu = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Anisette Server'")).firstMatch
        reach(menu); menu.tap(); sleep(1)
        button("Custom…").tap(); sleep(1); shot("custom")
        let f = app.alerts.textFields.firstMatch
        if check(f.waitForExistence(timeout: 4), "custom server dialog") {
            f.tap(); f.typeText("ftp://nope"); app.alerts.buttons["OK"].tap()
            check(text("look like a server address").waitForExistence(timeout: 5), "bad address shows an error"); shot("customerror")
            app.alerts.buttons["OK"].firstMatch.tap(); sleep(1)
        }
        let sw = app.switches.firstMatch; reach(sw); shot("reminders")
        sw.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if sb.alerts.firstMatch.waitForExistence(timeout: 6) { shot("permission"); sb.alerts.buttons["Allow"].tap() }
        sleep(1); shot("reminderson")
        check((sw.value as? String) == "1", "reminder switch is on (\(String(describing: sw.value)))")
        let reset = button("Reset Anisette Identity"); reach(reset); reset.tap(); sleep(1); shot("reset")
        let clean = button("Clean Up Keychain"); reach(clean); clean.tap(); sleep(1); shot("cleanup")
        app.buttons.matching(NSPredicate(format: "label == 'Clean Up Keychain'")).allElementsBoundByIndex.last(where: { $0.isHittable })?.tap(); check(text("Keychain cleaned").waitForExistence(timeout: 3), "cleanup confirmed")
    }

    func test5_ServersAndLogs() {
        launch(); tab(2)
        let t = button("Test Servers"); reach(t); t.tap(); sleep(14); shot("tester"); app.swipeUp(); sleep(1); shot("tester2")
        for s in app.staticTexts.allElementsBoundByIndex.prefix(60) { note(s.label) }
        button("Done").tap(); sleep(1)
        let logs = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Logs'")).firstMatch; reach(logs); logs.tap(); sleep(1); shot("logs")
    }

    /// The real servers, with an address that cannot belong to anyone.
    func real(_ env: [String: String], _ what: String) {
        launch(env: env); tab(2)
        button("Sign in").tap()
        let id = app.textFields["name@example.com"].firstMatch
        _ = id.waitForExistence(timeout: 5)
        id.tap(); id.typeText("ram6itoon-selftest-\(UUID().uuidString.prefix(8).lowercased())@example.invalid")
        let pw = app.secureTextFields.firstMatch; pw.tap(); pw.typeText("not-a-password")
        button("Continue").tap(); sleep(20); shot("progress")
        let a = app.alerts.firstMatch
        check(a.waitForExistence(timeout: 420), "\(what): ends with an answer"); shot("real")
        let answer = a.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
        note("REAL \(what): \(answer)")
        check(!["-29004", "-22410", "-45061", "503", "anisette server"].contains { answer.contains($0) }, "\(what): Apple judged the account, not the device")
    }
    func test9_Real() { real([:], "default server") }

    func test8_PersianPassword() {
        launch("fa", "fa_IR@calendar=persian"); tab(2); button("ورود").tap()
        let id = app.textFields["name@example.com"].firstMatch; _ = id.waitForExistence(timeout: 5)
        id.tap(); sleep(1); id.typeText("mock@test.dev"); shot("kbd1")
        let pw = app.secureTextFields.firstMatch
        for (k, way) in ["tap", "tapagain", "coordinate"].enumerated() {
            if way == "coordinate" { pw.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap() } else { pw.tap() }
            sleep(3); shot("kbd-\(way)")
            note("password \(way): focus=\(String(describing: pw.value(forKey: "hasKeyboardFocus"))) keyboards=\(app.keyboards.count) keys=\(app.keyboards.keys.allElementsBoundByIndex.prefix(12).map(\.label))")
            if k == 1, app.keyboards.keys["p"].exists { app.keyboards.keys["p"].tap(); app.keyboards.keys["w"].tap() } else { app.typeText("pw") }
            sleep(1); note("password after \(way): \(String(describing: pw.value))"); shot("typed-\(way)")
        }
        button("ادامه").tap()
        check(app.textFields["000000"].firstMatch.waitForExistence(timeout: 10), "fa: password accepted")
        let c = app.textFields["000000"].firstMatch; c.tap(); sleep(2); c.typeText("123456"); shot("code"); button("تأیید").tap()
        check(text("Mock Free").waitForExistence(timeout: 10), "fa: team picker"); text("Mock Free").tap(); sleep(2); shot("signedin"); tab(0); sleep(2); shot("list")
        let row = app.staticTexts["Dolphin"].firstMatch; reach(row); shot("list2"); row.tap(); sleep(1); shot("detail"); app.swipeUp(); sleep(1); shot("detail2")
    }

    func test7_Persian() {
        launch("fa", "fa_IR@calendar=persian"); shot("home"); tab(2); shot("settings")
        app.swipeUp(); sleep(1); shot("settings2"); app.swipeUp(); sleep(1); shot("settings3"); app.swipeDown(); app.swipeDown(); app.swipeDown(); sleep(1)
        login("ورود", "ادامه", "تأیید", code: "123456")
        check(text("Mock Free").waitForExistence(timeout: 8), "team picker"); shot("teams"); text("Mock Free").tap(); sleep(2); shot("signedin"); tab(0); sleep(2); shot("list")
        let row = app.staticTexts["Dolphin"].firstMatch; reach(row); shot("list2"); row.tap(); sleep(1); shot("detail"); app.swipeUp(); sleep(1); shot("detail2")
    }

    func asset(_ name: String) -> String { (try? String(contentsOfFile: "/tmp/assets/\(name)", encoding: .utf8)) ?? "" }
    func open(_ link: String) { app.open(URL(string: link)!); sleep(2) }
    func encoded(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! }
    func typeLink(_ s: String) {
        let f = app.textFields.matching(NSPredicate(format: "placeholderValue CONTAINS '.ipa'")).firstMatch
        reach(f); f.tap(); f.typeText(s); f.typeText("\n"); sleep(2)
    }

    func test10_Install() {
        launch(); tab(1); shot("empty")
        check(text("Before installing").waitForExistence(timeout: 5), "install tab opens")
        // Not signed in yet
        typeLink("http://127.0.0.1:8099/Test.ipa"); shot("options")
        check(button("Install").waitForExistence(timeout: 4), "install sheet opens")
        app.buttons.matching(NSPredicate(format: "label == 'Install'")).allElementsBoundByIndex.last?.tap()
        check(text("Sign in first").waitForExistence(timeout: 5), "asks to sign in"); shot("signinfirst")
        app.navigationBars.buttons["Done"].firstMatch.tap(); sleep(1)
        login("Sign in", "Continue", "Verify", code: "123456")
        check(text("Mock Free").waitForExistence(timeout: 8), "team picker"); text("Mock Free").tap(); sleep(2)
        tab(1)
        // Pairing file through SideStore's link
        open("ram6itoon://pairingFile?data=\(encoded(asset("pairing.b64")))")
        check(!app.alerts.firstMatch.exists, "a pairing file nobody asked for is ignored")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Pairing file'")).firstMatch.tap(); sleep(1); shot("pairing")
        button("Get It from SideStore").tap()
        check(text("isn't installed").waitForExistence(timeout: 5), "says SideStore is missing")
        open("ram6itoon://pairingFile?data=\(encoded(asset("pairing.b64")))"); shot("paired")
        check(text("connects through the loopback VPN").waitForExistence(timeout: 5), "pairing file is taken and its kind shown")
        app.navigationBars.buttons["Done"].firstMatch.tap(); sleep(1)
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Connection'")).firstMatch.tap(); sleep(1); shot("connection")
        app.navigationBars.buttons["Done"].firstMatch.tap(); sleep(1)
        // A file that isn't an app
        typeLink("127.0.0.1:8099/broken.ipa"); sleep(1)
        app.navigationBars.buttons["Done"].firstMatch.tap(); sleep(1)
        typeLink("http://127.0.0.1:8099/broken.ipa")
        app.buttons.matching(NSPredicate(format: "label == 'Install'")).allElementsBoundByIndex.last?.tap()
        check(text("no app in this file").waitForExistence(timeout: 15), "a broken file is explained"); shot("broken")
        app.navigationBars.buttons["Done"].firstMatch.tap(); sleep(1)
        // The real one: certificate limit, then SideStore's certificate
        typeLink("http://127.0.0.1:8099/Test.ipa")
        sleep(2); for w in app.switches.allElementsBoundByIndex { note("switch \(w.label) = \(String(describing: w.value)) \(w.frame)") }
        let ext = app.switches.matching(NSPredicate(format: "label CONTAINS 'extensions'")).firstMatch
        ext.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap(); sleep(1)
        note("after a coordinate tap: \(String(describing: ext.value))")
        if (ext.value as? String) != "1" { ext.switches.firstMatch.tap(); sleep(1); note("after a tap on the switch: \(String(describing: ext.value))") }
        if (ext.value as? String) != "1" { app.switches.element(boundBy: 3).press(forDuration: 0.1); sleep(1); note("after a press: \(String(describing: ext.value))") }
        shot("extensions"); check((ext.value as? String) == "1", "extensions are kept")
        app.buttons.matching(NSPredicate(format: "label == 'Install'")).allElementsBoundByIndex.last?.tap()
        check(text("already has a certificate").waitForExistence(timeout: 30), "certificate limit is explained"); shot("limit")
        button("Set Up the Certificate").tap(); sleep(1); shot("certificate")
        button("Get It from SideStore").tap(); sleep(1)
        open("ram6itoon://certificate?data=\(encoded(asset("p12.b64")))&password=\(encoded("side pass"))"); shot("certin")
        check(text("This app has a certificate").waitForExistence(timeout: 5), "SideStore's certificate is taken")
        reach(button("Show Certificates")); button("Show Certificates").tap(); sleep(2); shot("portalcerts")
        check(text("Used by this app").exists, "certificate matched with Apple's list")
        app.navigationBars.buttons.matching(NSPredicate(format: "label == 'Done'")).allElementsBoundByIndex.last?.tap(); sleep(1)
        reach(button("Try Again")); button("Try Again").tap(); sleep(3); shot("progress")
        check(text("is on the home screen").waitForExistence(timeout: 90), "installed"); shot("done")
        for t in app.staticTexts.allElementsBoundByIndex { note(t.label) }
        app.buttons.matching(NSPredicate(format: "label == 'Done'")).allElementsBoundByIndex.last?.tap(); sleep(2); shot("list")
        check(text("Installed by this app").exists, "app is on the list")
        check(text("6d").exists, "days left are shown")
        reach(button("Refresh")); button("Refresh").tap(); sleep(4); shot("refreshed")
        check(!app.alerts.firstMatch.exists, "refresh works")
        button("Remove").tap(); sleep(1); shot("remove")
        button("Remove from iPhone").tap(); sleep(3); shot("removed")
        check(!text("Installed by this app").exists, "removed")
    }

    /// The Rust engine itself, asked to connect where nothing answers.
    func test11_EngineAndSources() {
        launch(env: ["REALLINK": "1"]); tab(1); sleep(6)
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Pairing file'")).firstMatch.tap(); sleep(1)
        button("Get It from SideStore").tap(); sleep(1)
        open("ram6itoon://pairingFile?data=\(encoded(asset("pairing.b64")))")
        app.navigationBars.buttons["Done"].firstMatch.tap(); sleep(1)
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Connection'")).firstMatch.tap(); sleep(1)
        button("Test the Connection").tap()
        check(text("loopback VPN is off").waitForExistence(timeout: 40), "engine says the VPN is off"); shot("vpnoff")
        app.navigationBars.buttons["Done"].firstMatch.tap(); sleep(1)
        reach(button("Get")); shot("apps")
        check(app.staticTexts["ram 6itoon"].exists, "own source loaded")
        let sources = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Sources'")).firstMatch
        reach(sources, up: false); sources.tap(); sleep(1); shot("sources")
        for name in ["UTM", "LiveContainer", "Provenance", "SideStore Team Picks"] {
            let add = app.buttons.matching(NSPredicate(format: "label == 'Add'")).element(boundBy: 1)
            guard add.exists else { break }
            add.tap(); sleep(5); note("added \(name)")
        }
        shot("sources2")
        app.navigationBars.buttons.firstMatch.tap(); sleep(1); reach(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All '")).firstMatch); shot("apps2")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All '")).firstMatch.tap(); sleep(2); shot("all")
    }

    func test12_Persian() {
        launch("fa", "fa_IR"); tab(1); sleep(4); shot("top"); app.swipeUp(); sleep(1); shot("bottom")
        app.swipeDown(velocity: .fast); sleep(1)
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'اتصال'")).firstMatch.tap(); sleep(1); shot("connection"); app.swipeUp(); sleep(1); shot("connection2")
    }
}
