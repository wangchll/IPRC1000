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

private final class PermissionFileSource: NSView, NSDraggingSource {
    var dragging = false
    var dropped: () -> Void = {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        guard !dragging, Bundle.main.bundleURL.pathExtension == "app" else { return }
        dragging = true
        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        let point = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: point.x - 20, y: point.y - 20, width: 40, height: 40),
                              contents: NSApp.applicationIconImage)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
        if !operation.isEmpty { dropped() }
    }
}

@MainActor
final class PermissionGuide {
    private var session: Task<Void, Never>?

    func close() {
        session?.cancel()
        session = nil
    }

    static func origin(beside frame: CGRect, in screen: CGRect, size: CGSize) -> CGPoint {
        let right = frame.maxX + 12
        let left = frame.minX - size.width - 12
        let x = right + size.width <= screen.maxX ? right : max(screen.minX, left)
        let y = min(frame.maxY - 48, screen.maxY) - size.height
        return CGPoint(x: x, y: max(screen.minY, y))
    }

    private static func settingsFrame(pid: pid_t) -> CGRect? {
        guard let top = NSScreen.screens.first?.frame.maxY,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return nil }
        for window in windows where window[kCGWindowOwnerPID as String] as? pid_t == pid &&
            window[kCGWindowLayer as String] as? Int == 0 {
            guard let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width > 440, rect.height > 300 else { continue }
            return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
        }
        return nil
    }

    func show(_ permission: GuidedPermission, model: AppModel) {
        close()
        guard !permission.granted else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 310),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        let source = PermissionFileSource()
        let card = PermissionCard(permission: permission, source: source, close: { [weak self] in self?.close() })
        let host = NSHostingView(rootView: card)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        session = Task { [weak model] in
            defer { panel.orderOut(nil) }
            // A dismissed first-time system prompt may never open Settings.
            var deadline = ContinuousClock.now + .seconds(30)
            var lastFrame: CGRect?
            var shown = false
            while !Task.isCancelled && ContinuousClock.now < deadline {
                if !source.dragging {
                    if permission.granted {
                        model?.refreshPermissions()
                        if panel.isVisible {
                            host.rootView = PermissionCard(permission: permission, source: source, close: card.close, granted: true)
                            try? await Task.sleep(for: .milliseconds(900))
                        }
                        return
                    }
                    let front = NSWorkspace.shared.frontmostApplication
                    if front?.bundleIdentifier == "com.apple.systempreferences", let pid = front?.processIdentifier {
                        let frame = Self.settingsFrame(pid: pid)
                        if frame == nil && lastFrame != nil { return }
                        if !panel.isVisible || frame != lastFrame {
                            let screen = NSScreen.screens.first { screen in
                                frame.map { screen.frame.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false
                            } ?? NSScreen.main
                            if let area = screen?.visibleFrame {
                                panel.setFrameOrigin(Self.origin(beside: frame ?? area, in: area, size: panel.frame.size))
                            }
                            lastFrame = frame
                            panel.orderFrontRegardless()
                            if !shown { deadline = ContinuousClock.now + .seconds(300) }
                            shown = true
                        }
                    } else {
                        if panel.isVisible {
                            panel.orderOut(nil)
                            deadline = min(deadline, ContinuousClock.now + .seconds(20))
                        }
                        if shown && front?.processIdentifier == ProcessInfo.processInfo.processIdentifier { return }
                    }
                }
                try? await Task.sleep(for: .milliseconds(500))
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
    let source: PermissionFileSource
    let close: () -> Void
    var granted = false
    @State private var dropped = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("允许\(permission.rawValue)").font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("关闭引导")
            }
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
                VStack(alignment: .leading) {
                    Text("IPRC1000 Adapter").bold()
                    Text(granted ? "已允许" : dropped ? "请确认列表中的开关" : "从这里拖入系统设置")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: granted ? "checkmark.circle.fill" : "hand.draw.fill")
                    .foregroundStyle(granted ? Color.green : Color.accentColor)
            }
            .padding(10).background(.background, in: RoundedRectangle(cornerRadius: 12))
            .overlay { if !granted { DragSurface(source: source) } }
            PermissionDemo(permission: permission)
            Text("列表里已有应用？直接开启即可。也可点「＋」从应用程序中添加。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 264).padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .onAppear { source.dropped = { [binding = $dropped] in binding.wrappedValue = true } }
        .onDisappear { source.dropped = {} }
    }
}
