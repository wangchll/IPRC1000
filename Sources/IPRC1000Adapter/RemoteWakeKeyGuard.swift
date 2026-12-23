import CRemoteSupport
import CoreGraphics
import Foundation
import IOKit
import os

/// The exclusive HID open runs after device enumeration. Cover that window at
/// the session event tap, using the event's own sender rather than its key code.
@MainActor
final class RemoteWakeKeyGuard {
    private static let logger = Logger(subsystem: "local.iprc1000.adapter", category: "WakeKeyGuard")
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var address = ""
    private var senders: [UInt64: Bool] = [:]

    static func matches(vendor: Int?, product: Int?, name: String?, transport: String?,
                        serial: String?, address: String) -> Bool? {
        guard TargetRemote.normalizedAddress(address).count == 12 else { return false }
        guard let vendor, let product else { return nil }
        guard vendor == TargetRemote.vendorID && product == TargetRemote.productID else { return false }
        // A new service may still be publishing its identity. Do not cache an
        // incomplete identity as a permanent non-target during cold attachment.
        guard let name, let transport, let serial else { return nil }
        return name == TargetRemote.productName && transport == "Bluetooth"
            && TargetRemote.normalizedAddress(serial) == TargetRemote.normalizedAddress(address)
    }

    enum Action { case pass, release }

    static func action(type: CGEventType, senderID: UInt64, target: Bool, marker: Int64) -> Action {
        guard senderID != 0, target, marker != RemoteKeyCode.syntheticMarker else { return .pass }
        switch type {
        case .keyDown: return .release
        default: return .pass
        }
    }

    func start(address: String) -> Bool {
        if tap != nil { return true }
        guard iprc_event_sender_available() != 0 else {
            Self.logger.error("target wake guard cannot attribute event senders on this system")
            return false
        }
        self.address = address
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                MainActor.assumeIsolated {
                    let guardKeys = Unmanaged<RemoteWakeKeyGuard>.fromOpaque(context).takeUnretainedValue()
                    guardKeys.filter(type: type, event: event)
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: context),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            Self.logger.error("target wake guard could not create session event tap")
            return false
        }
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        Self.logger.notice("target wake guard armed before exclusive connection")
        return true
    }

    func stop() {
        if let tap { CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        tap = nil
        senders.removeAll()
    }

    private func filter(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            Self.logger.error("target wake guard re-enabled after tap interruption")
            return
        }
        let marker = event.getIntegerValueField(.eventSourceUserData)
        guard marker != RemoteKeyCode.syntheticMarker else { return }
        let sender = iprc_event_sender_id(event)
        guard sender != 0 else { return }
        if senders[sender] == nil { senders[sender] = isTarget(sender) }
        switch Self.action(type: type, senderID: sender, target: senders[sender] == true, marker: marker) {
        case .pass:
            return
        case .release:
            let repeatKey = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            // Keep this verified sender/key's original event, but turn a leaked
            // press or stale repeat into a release before applications see it.
            // Never guess a global M release from a cached HID press alone.
            event.type = .keyUp
            event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
            event.setIntegerValueField(.eventSourceUserData, value: RemoteKeyCode.syntheticMarker)
            Self.logger.notice("neutralized target raw key-down sender=\(sender) repeat=\(repeatKey)")
        }
    }

    private func isTarget(_ sender: UInt64) -> Bool? {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(sender))
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        func property(_ key: String) -> Any? {
            IORegistryEntrySearchCFProperty(entry, kIOServicePlane, key as CFString, kCFAllocatorDefault,
                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
        }
        return Self.matches(vendor: (property("VendorID") as? NSNumber)?.intValue,
            product: (property("ProductID") as? NSNumber)?.intValue,
            name: property("Product") as? String, transport: property("Transport") as? String,
            serial: property("SerialNumber") as? String, address: address)
    }
}
