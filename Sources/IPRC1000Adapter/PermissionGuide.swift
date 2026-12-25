import SwiftUI
import IOKit.hid

enum GuidedPermission: String, Identifiable {
    case monitoring = "输入监控"
    case accessibility = "辅助功能"

    var id: String { rawValue }
    var granted: Bool {
        switch self {
        case .monitoring: IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        case .accessibility: AXIsProcessTrusted()
        }
    }
}

// Keep the demonstration separate from both the real drag source and the OS permission state.
struct PermissionDemo: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    let permission: GuidedPermission

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("操作演示 · \(permission.rawValue)", systemImage: "play.rectangle")
                .font(.caption.bold()).foregroundStyle(.secondary)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
                illustration(at: reduceMotion ? 3.8 : context.date.timeIntervalSince(start)
                    .truncatingRemainder(dividingBy: 5))
            }
            Text("① 将应用拖入「\(permission.rawValue)」列表。\n② 打开右侧开关，按系统提示确认。")
                .font(.callout).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        }.frame(width: 264, alignment: .leading)
    }

    private func illustration(at t: Double) -> some View {
        let drag = min(1, max(0, (t - 0.5) / 1.3))
        let travel = min(1, max(0, (t - 2.1) / 1.1))
        let toggle = min(1, max(0, (t - 3.4) / 0.2))
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.07))
            HStack {
                Color.clear.frame(width: 26)
                Text("IPRC1000").font(.callout.weight(.medium))
                Spacer()
                Capsule().fill(toggle > 0 ? Color.green : Color.secondary.opacity(0.35))
                    .frame(width: 32, height: 19)
                    .overlay(alignment: .leading) {
                        Circle().fill(.white).frame(width: 15).offset(x: 2 + 13 * toggle)
                    }
            }
            .padding(.horizontal, 10).frame(width: 178, height: 44)
            .background(.background, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(.tint.opacity(drag < 1 ? 0.65 : 0)))
            .position(x: 164, y: 40)
            Image(systemName: "arrow.right").foregroundStyle(.secondary).position(x: 59, y: 40)
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36)
                .opacity(reduceMotion ? 1 : 0.28).position(x: 28, y: 40)
            Image(nsImage: NSApp.applicationIconImage).resizable()
                .frame(width: 36 - 6 * drag, height: 36 - 6 * drag)
                .position(x: 28 + 70 * drag, y: 40 - 11 * sin(.pi * drag))
            if !reduceMotion {
                Image(systemName: "cursorarrow").font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.black).shadow(color: .white, radius: 1)
                    .scaleEffect((3.25...3.5).contains(t) ? 0.75 : 1)
                    .position(x: 38 + 70 * drag + 124 * travel, y: 53 - 11 * sin(.pi * drag))
            }
        }.frame(width: 264, height: 80).accessibilityHidden(true)
    }
}

enum PermissionPhase: Equatable {
    case idle, dragging, checking, waiting, retry, granted

    var hint: String {
        switch self {
        case .idle: "列表中已有应用？直接打开对应开关即可。"
        case .dragging: "在权限列表中松开鼠标。"
        case .checking: "正在向系统确认授权状态…"
        case .waiting: "请打开应用旁的开关，按系统提示确认。"
        case .retry: "未放入列表。请重试，或点「＋」手动添加。"
        case .granted: "授权已生效，可以返回向导继续设置。"
        }
    }

    static func afterDrop(accepted: Bool, elapsed: Duration) -> Self {
        guard accepted else { return .retry }
        return elapsed < .milliseconds(1500) ? .checking : .waiting
    }
}

private final class PermissionFileSource: NSView, NSDraggingSource, ObservableObject {
    @Published var phase: PermissionPhase = .idle
    @Published var arrow = "arrow.up"
    @Published var fallback = false
    private var press: CGPoint?
    private var dropTime: ContinuousClock.Instant?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { press = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { press = nil }
    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow
        guard let press, hypot(point.x - press.x, point.y - press.y) >= 4,
              phase != .granted, Bundle.main.bundleURL.pathExtension == "app" else { return }
        self.press = nil
        phase = .dragging
        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        let origin = convert(point, from: nil)
        item.setDraggingFrame(NSRect(x: origin.x - 22, y: origin.y - 22, width: 44, height: 44),
                              contents: NSApp.applicationIconImage)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dropTime = .now
        phase = .afterDrop(accepted: operation.contains(.copy), elapsed: .zero)
    }
    func updateWaiting() {
        if phase == .checking, let dropTime, PermissionPhase.afterDrop(accepted: true, elapsed: ContinuousClock.now - dropTime) == .waiting {
            phase = .waiting
        }
    }
}

@MainActor
final class PermissionGuide {
    private var session: Task<Void, Never>?

    func close() {
        session?.cancel()
        session = nil
    }

    static func placement(_ permission: GuidedPermission, beside frame: CGRect?, in screen: CGRect,
                          size: CGSize) -> (origin: CGPoint, arrow: String) {
        let area = screen.insetBy(dx: 8, dy: 8)
        if let frame {
            // Input Monitoring has a short list. Keep the longer Accessibility list unobstructed.
            let below = CGPoint(x: frame.midX + 114 - size.width / 2, y: frame.maxY - 340 - size.height)
            if permission == .monitoring, frame.width >= 570,
               area.contains(CGRect(origin: below, size: size)) {
                return (below, "arrow.up")
            }
            let y = max(area.minY, min(frame.maxY - 108, area.maxY) - size.height)
            for (x, arrow) in [(frame.maxX + 14, "arrow.left"), (frame.minX - size.width - 14, "arrow.right")] {
                let point = CGPoint(x: x, y: y)
                if area.contains(CGRect(origin: point, size: size)) { return (point, arrow) }
            }
        }
        return (CGPoint(x: area.maxX - size.width, y: area.minY), "arrow.up.left")
    }

    private static func settingsWindow(pid: pid_t) -> (frame: CGRect?, modal: Bool) {
        guard let top = NSScreen.screens.first?.frame.maxY,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return (nil, false) }
        var frames: [CGRect] = []
        for window in windows where window[kCGWindowOwnerPID as String] as? pid_t == pid &&
            window[kCGWindowLayer as String] as? Int == 0 {
            guard let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width > 240, rect.height > 90 else { continue }
            frames.append(CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height))
        }
        guard let frame = frames.first(where: { $0.width >= 500 && $0.height > 350 }) else { return (nil, false) }
        return (frame, frames.first != frame)
    }

    func show(_ permission: GuidedPermission, model: AppModel) {
        close()
        guard !permission.granted else { return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.worksWhenModal = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        let source = PermissionFileSource()
        let card = PermissionCard(permission: permission, source: source, close: { [weak self] in self?.close() },
                                  reopen: { [weak model] in model?.openPermissionPane(permission) })
        let host = NSHostingView(rootView: card)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        session = Task { [weak model] in
            defer { panel.orderOut(nil) }
            let started = ContinuousClock.now
            var deadline = started + .seconds(30)
            var shown = false
            var foundWindow = false
            var missing = 0
            while !Task.isCancelled && ContinuousClock.now < deadline {
                if source.phase != .dragging {
                    let front = NSWorkspace.shared.frontmostApplication
                    let settings = front.flatMap { $0.bundleIdentifier == "com.apple.systempreferences" ? $0 : nil }
                    let window = settings.map { Self.settingsWindow(pid: $0.processIdentifier) } ?? (frame: nil, modal: false)
                    if panel.isVisible && (settings == nil || window.modal) { panel.orderOut(nil) }
                    if permission.granted {
                        source.phase = .granted
                        model?.refreshPermissions()
                        if panel.isVisible { try? await Task.sleep(for: .milliseconds(900)) }
                        return
                    }
                    source.updateWaiting()
                    if settings != nil && !window.modal {
                        if window.frame == nil && foundWindow {
                            missing += 1
                            if missing >= 3 { return }
                        } else if window.frame != nil || ContinuousClock.now - started > .seconds(2.5) {
                            missing = 0
                            let screen = NSScreen.screens.first { screen in
                                window.frame.map { screen.frame.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false
                            } ?? NSScreen.main
                            if let area = screen?.visibleFrame {
                                let placement = Self.placement(permission, beside: window.frame, in: area, size: panel.frame.size)
                                if source.arrow != placement.arrow { source.arrow = placement.arrow }
                                if source.fallback != (window.frame == nil) { source.fallback = window.frame == nil }
                                if panel.frame.origin != placement.origin { panel.setFrameOrigin(placement.origin) }
                                if !panel.isVisible { panel.orderFrontRegardless() }
                                if !foundWindow && window.frame != nil {
                                    deadline = ContinuousClock.now + .seconds(300)
                                    foundWindow = true
                                }
                                shown = true
                            }
                        }
                    } else if shown && front?.processIdentifier == ProcessInfo.processInfo.processIdentifier { return }
                }
                try? await Task.sleep(for: .milliseconds(350))
            }
        }
    }
}

private struct DragSurface: NSViewRepresentable {
    let source: PermissionFileSource
    func makeNSView(context: Context) -> PermissionFileSource { source }
    func updateNSView(_ nsView: PermissionFileSource, context: Context) {}
}

private struct PermissionCard: View {
    let permission: GuidedPermission
    @ObservedObject var source: PermissionFileSource
    let close: () -> Void
    let reopen: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let done = source.phase == .granted
        let active = source.phase == .idle || source.phase == .retry
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(permission.rawValue, systemImage: "lock.shield").font(.headline)
                Spacer()
                if !done { Button("重新打开", action: reopen).buttonStyle(.link).font(.caption) }
                Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title3) }
                    .buttonStyle(.plain).accessibilityLabel("关闭引导")
            }
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                    .overlay {
                        if active && !reduceMotion { DragCue(arrow: source.arrow) }
                    }
                VStack(alignment: .leading, spacing: 3) {
                    Text("IPRC1000 Adapter").bold()
                    Text(done ? "已允许" : active ? "按住此处，拖入权限列表" : source.phase == .dragging ? "拖放到列表中" : "确认右侧开关")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if source.phase == .checking {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: done ? "checkmark.circle.fill" : source.phase == .waiting ? "switch.2" : source.arrow)
                        .font(.title2.bold()).foregroundStyle(done ? Color.green : Color.accentColor)
                }
            }
            .padding(9).background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.tint.opacity(0.6), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
            .overlay { if !done { DragSurface(source: source) } }
            Text(source.fallback && source.phase == .idle ? "找不到设置窗口？点「重新打开」定位权限页。" : source.phase.hint)
                .font(.callout).foregroundStyle(source.phase == .retry ? Color.orange : Color.secondary)
                .frame(height: 34, alignment: .topLeading)
        }
        .frame(width: 274).padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

// Demonstrate the gesture on the draggable file itself; the cursor never intercepts input.
private struct DragCue: View {
    let arrow: String
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let time = context.date.timeIntervalSince(start).truncatingRemainder(dividingBy: 2.8)
            let t = min(1, max(0, (time - 0.55) / 1.15))
            let left = arrow == "arrow.left" || arrow == "arrow.up.left"
            let vertical = arrow.hasPrefix("arrow.up")
            Image(systemName: "hand.point.up.left.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white).shadow(color: .black.opacity(0.9), radius: 1.5)
                .scaleEffect(time > 0.35 && time < 0.6 ? 0.78 : 1)
                .offset(x: 8 + (left ? -30 : vertical ? 0 : 19) * t, y: 12 - (vertical ? 36 : 10) * t)
                .opacity(min(1, max(0, min(time * 5, (2.15 - time) * 3))))
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
