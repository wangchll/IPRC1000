import Foundation
import IOBluetooth
import os

/// Use monotonic time. Repeated key-down reports must not extend the watchdog.
struct VoiceLinkWindow {
    private(set) var held = false
    private var deadline: TimeInterval = 0

    mutating func update(_ report: [UInt8], now: TimeInterval) {
        guard HIDReportParser.isValidKeyboardReport(report) else { return }
        let down = HIDReportParser.rawUsages(from: report).contains(RemoteKey.microphone.rawValue)
        guard held != down else { return }
        held = down
        deadline = down ? now + 120 : min(deadline, now + 1.0)
    }

    func active(at now: TimeInterval) -> Bool { now < deadline }
}

/// On some Macs the HID link remains in sniff mode while carrying PCM. A short,
/// outbound SDP channel causes the system to wake that link. Never write to
/// the channel or touch a system-owned HID channel, the controller or its policy.
@MainActor
final class VoiceLinkActivity {
    private final class Listener: NSObject, IOBluetoothL2CAPChannelDelegate {}
    private static let log = Logger(subsystem: "local.iprc1000.adapter", category: "VoiceLink")
    var sniff = false
    private var window = VoiceLinkWindow()
    private var job: Task<Void, Never>?
    private var channel: IOBluetoothL2CAPChannel?
    private var listener: Listener?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func keyboard(_ report: [UInt8], target: IOBluetoothDevice) {
        window.update(report, now: now)
        guard window.held, window.active(at: now), job == nil else { return }
        job = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            Self.log.notice("remote voice link activity started")
            var pulses = 0
            defer {
                if !Task.isCancelled {
                    closeChannel()
                    job = nil
                }
                Self.log.notice("remote voice link activity ended attempts=\(pulses, privacy: .public)")
            }
            // Cold reconnect: HID may precede the first Mode Change. Opening SDP
            // before sniff starts can leave the request pending for the whole press.
            while !Task.isCancelled, window.active(at: now) {
                guard sniff else {
                    do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                    continue
                }
                guard target.isConnected(), target.isPaired(),
                      target.name == TargetRemote.productName else { return }
                let observer = Listener()
                var opened: IOBluetoothL2CAPChannel?
                let status = target.openL2CAPChannelAsync(&opened, withPSM: 1, delegate: observer)
                guard status == 0, let opened else {
                    Self.log.error("SDP wake unavailable status=\(status, privacy: .public)")
                    return
                }
                listener = observer
                channel = opened
                pulses += 1
                do {
                    try await Task.sleep(for: .milliseconds(500))
                    try Task.checkCancellation()
                    closeChannel()
                    try await Task.sleep(for: .milliseconds(220))
                } catch { return }
            }
        }
    }

    private func closeChannel() {
        if let channel, !channel.isIncoming(), channel.psm == 1 {
            _ = channel.close()
        }
        channel = nil
        listener = nil
    }

    func stop() {
        sniff = false
        job?.cancel()
        job = nil
        window = VoiceLinkWindow()
        closeChannel()
    }
}
