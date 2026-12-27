//
//  SelfPairing.swift
//  ram 6itoon
//
//  Pairs this iPhone with the app, without a computer or a file. iOS 27 lists
//  the app under Settings › Privacy & Security › Developer Mode while it waits
//  here, so the app has to keep running behind Settings.
//

import AVFoundation
import Foundation
import InstallKit
import UIKit
import UserNotifications

@MainActor
final class SelfPairing: NSObject, ObservableObject {
    enum State: Equatable {
        case idle
        case waiting
        /// The code to type into Settings.
        case code(String)
        case done
        case failed(String)
    }

    static var isSupported: Bool {
        if #available(iOS 27, *) { return true }
        return false
    }

    @Published private(set) var state: State = .idle
    /// iOS doesn't let the app announce itself, so Settings can't list it.
    @Published private(set) var isHidden = false

    private var host: PairingHost?
    private var service: NetService?
    private let presence = BackgroundPresence()
    private static let notification = "self-pairing-code"

    var isRunning: Bool {
        switch state {
        case .waiting, .code: return true
        default: return false
        }
    }

    func start() {
        guard !isRunning else { return }
        do {
            let host = try PairingHost(existing: InstallCenter.shared.pairingFile,
                                       irk: Keychain.shared.installData(for: "host-irk"))
            self.host = host
            announce(host.announcement)
            presence.begin()
            state = .waiting
            isHidden = false
            LogStore.shared.append("Waiting for this iPhone to pair on port \(host.announcement.port)")
            askForNotifications()
            Task { await wait(for: host) }
        } catch {
            fail(error)
        }
    }

    func cancel() {
        guard isRunning else { return }
        host?.cancel()
        finish()
        state = .idle
    }

    private func wait(for host: PairingHost) async {
        do {
            let result = try await host.wait { [weak self] code in
                Task { @MainActor [weak self] in
                    guard let self, self.host === host else { return }
                    self.state = .code(code)
                    self.notify(code)
                    Haptics.tap()
                }
            }
            guard self.host === host else { return }
            Keychain.shared.setInstallData(result.irk, for: "host-irk")
            try InstallCenter.shared.setPairing(result.file)
            LogStore.shared.append("Paired with \(result.device)")
            finish()
            state = .done
            Haptics.success()
        } catch {
            guard self.host === host else { return }
            finish()
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        LogStore.shared.append("Pairing failed: \(error.localizedDescription)")
        if (error as? EngineError)?.code == "pairing_code" {
            state = .failed("Pairing wasn't finished. Check the code and try again.".loc)
        } else {
            state = .failed(error.localizedDescription)
        }
        Haptics.error()
    }

    private func finish() {
        service?.stop()
        service = nil
        host = nil
        presence.end()
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notification])
    }

    // MARK: Bonjour

    private func announce(_ announcement: PairingHost.Announcement) {
        let service = NetService(domain: "local.", type: "_remotepairing-pairable-host._tcp.",
                                 name: announcement.identifier, port: announcement.port)
        service.setTXTRecord(NetService.data(fromTXTRecord: announcement.records.mapValues { Data($0.utf8) }))
        service.delegate = self
        service.publish()
        self.service = service
    }

    // MARK: The code, above Settings

    private func askForNotifications() {
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    private func notify(_ code: String) {
        let content = UNMutableNotificationContent()
        content.title = "Pairing code: %@".localizeWithFormat(code)
        content.body = "Type it into Settings to pair ram 6itoon.".loc
        content.sound = .default
        content.interruptionLevel = .active
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: Self.notification, content: content, trigger: nil))
    }
}

extension SelfPairing: NetServiceDelegate {
    nonisolated func netServiceDidPublish(_ sender: NetService) {
        Task { @MainActor in
            guard self.service === sender else { return }
            self.isHidden = false
        }
    }

    /// Fails as long as the question about the local network isn't answered,
    /// so it's tried again until it works or the person gives up.
    nonisolated func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        let code = errorDict[NetService.errorCode]?.intValue ?? 0
        Task { @MainActor in
            guard self.isRunning, self.service === sender, let host = self.host else { return }
            LogStore.shared.append("Bonjour: \(code)")
            try? await Task.sleep(for: .seconds(2))
            guard self.isRunning, self.host === host else { return }
            self.isHidden = true
            sender.stop()
            self.announce(host.announcement)
        }
    }
}

/// Keeps the app running while another one is in front, by playing silence
/// beside whatever else is playing. Used only while pairing or installing.
@MainActor
final class BackgroundPresence {
    private var isOn = false
    private var task: UIBackgroundTaskIdentifier = .invalid

    func begin() {
        guard !isOn else { return }
        isOn = true
        task = UIApplication.shared.beginBackgroundTask(withName: "ram 6itoon") { [weak self] in
            MainActor.assumeIsolated { self?.endTask() }
        }
        Silence.shared.begin()
    }

    func end() {
        guard isOn else { return }
        isOn = false
        Silence.shared.end()
        endTask()
    }

    private func endTask() {
        if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        task = .invalid
    }
}

/// The audio session answers when iOS's audio service does, which can take
/// seconds, so nothing here runs on the main thread. There's one session for
/// the whole app: it stays on until the last one who needs it is done.
private final class Silence: @unchecked Sendable {
    static let shared = Silence()

    private let queue = DispatchQueue(label: "ram6itoon.silence", qos: .userInitiated)
    // Only touched on the queue.
    private var users = 0
    private var player: AVAudioPlayer?

    private init() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.queue.async { if self.users > 0 { self.play() } }
        }
    }

    func begin() {
        queue.async {
            self.users += 1
            if self.users == 1 { self.play() }
        }
    }

    func end() {
        queue.async {
            self.users -= 1
            guard self.users == 0 else { return }
            self.player?.stop()
            self.player = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func play() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: .mixWithOthers)
        try? session.setActive(true)
        if player == nil {
            player = try? AVAudioPlayer(data: Self.silence)
            player?.numberOfLoops = -1
            player?.volume = 0
        }
        player?.play()
    }

    /// One second of nothing, as a WAV file.
    private static let silence: Data = {
        let rate: UInt32 = 8000
        let samples = Data(count: Int(rate) * 2)
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: value.utf8) }
        func number<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        text("RIFF"); number(UInt32(36 + samples.count)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(rate); number(rate * 2); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(samples.count)); file.append(samples)
        return file
    }()
}
