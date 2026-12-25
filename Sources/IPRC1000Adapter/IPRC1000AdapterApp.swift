import AppKit
import CRemoteSupport
import IOKit.hid
import Darwin
import SwiftUI
import UniformTypeIdentifiers

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var model = AppModel()
    private var awaitingLaunchChoice = CommandLine.arguments.dropFirst().elementsEqual(["--installation-complete"])
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private let statusPopover = NSPopover()

    static func main() {
        if CommandLine.arguments.dropFirst().elementsEqual(["--capture-service"]) {
            Darwin.exit(iprc_service_run { address, fd in
                MainActor.assumeIsolated {
                    guard let address else { return 64 }
                    return TemporaryVoiceCapture.run(address: String(cString: address), channel: fd)
                }
            })
        }
        if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--scoped-hci-trace-guard" {
            Darwin.exit(ScopedHCITraceGuard.run())
        }
        if CommandLine.arguments == [CommandLine.arguments[0], "--scoped-hci-trace-guard", "--session"] {
            Darwin.exit(ScopedHCITraceGuard.run(session: true))
        }
        if (CommandLine.arguments.count == 3 || (CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--replay-wechat-rapid")),
           ["--replay-wechat", "--replay-wechat-rapid"].contains(CommandLine.arguments[1]) {
            Darwin.exit(WeChatReplay.run(path: CommandLine.arguments[2], rapid: CommandLine.arguments[1] == "--replay-wechat-rapid",
                secondPath: CommandLine.arguments.count == 4 ? CommandLine.arguments[3] : nil))
        }
        if CommandLine.arguments.contains("--hci-capture-helper") {
            guard CommandLine.arguments.count == 3 else { Darwin.exit(64) }
            Darwin.exit(TemporaryVoiceCapture.run(address: CommandLine.arguments[2]))
        }
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--check-hci-trace" {
            guard let text = try? String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8) else {
                Darwin.exit(1)
            }
            let frames = text.split(separator: "\n").compactMap {
                HCIVoiceLine.parse(String($0), address: CommandLine.arguments[3])
            }
            print("HCI replay: \(frames.count) verified frames, \(frames.count * 320) PCM samples")
            Darwin.exit(frames.isEmpty ? 1 : 0)
        }
        if CommandLine.arguments.contains("--self-test") {
            Darwin.exit(SelfTest.run() ? 0 : 1)
        }
        if CommandLine.arguments.contains("--request-device-input-access") {
            guard geteuid() != 0 else {
                fputs("Input Monitoring must be requested by the logged-in user before administrator execution.\n", stderr)
                Darwin.exit(77)
            }
            let granted = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            print(granted ? "Input Monitoring granted" : "Enable this diagnostic in System Settings > Privacy & Security > Input Monitoring")
            Darwin.exit(granted ? 0 : 77)
        }
        if CommandLine.arguments.contains("--diagnose-exclusive") {
            let args = CommandLine.arguments
            guard args.count == 3, args[2].count == 12,
                  args[2].allSatisfy({ $0.isHexDigit }) else { Darwin.exit(64) }
            let address = args[2]
            Darwin.exit(DiagnosticRunner.runExclusive(address: address))
        }
        if CommandLine.arguments.contains("--diagnose") {
            Darwin.exit(DiagnosticRunner.run())
        }
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        application.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if awaitingLaunchChoice {
            let alert = NSAlert()
            alert.messageText = "IPRC1000 Adapter 已安装"
            alert.informativeText = "现在打开应用，或稍后从「应用程序」启动。关闭此窗口不会启用遥控器接管。"
            alert.addButton(withTitle: "立即打开")
            alert.addButton(withTitle: "关闭").keyEquivalent = "\u{1b}"
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else {
                NSApp.terminate(nil)
                return
            }
            awaitingLaunchChoice = false
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = StatusIcon.make()
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("IPRC1000 遥控器适配")
            button.toolTip = "IPRC1000 遥控器适配"
            button.target = self
            button.action = #selector(toggleStatusPopover(_:))
        }
        statusPopover.behavior = .transient
        statusPopover.animates = true
        statusPopover.contentSize = NSSize(width: 390, height: 480)
        statusPopover.contentViewController = NSHostingController(rootView: StatusPopoverView(
            model: model,
            openSettings: { [weak self] in self?.showSettings(nil) },
            requestPermissions: { [weak self] in self?.requestPermissions(nil) },
            quit: { [weak self] in self?.quit(nil) }
        ))
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(waking), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(leavingSession), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(focusChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        model.start()
        showSettings(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !awaitingLaunchChoice else { return false }
        showSettings(nil)
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) { if !awaitingLaunchChoice { model.refreshPermissions() } }

    @objc private func focusChanged() { model.cancelGestures() }
    @objc private func closingSettings() { model.permissionGuide.close(); model.testingKeys = false }
    @objc private func sleeping() { model.prepareForSleep() }
    @objc private func waking() { model.resumeAfterSleep() }
    @objc private func leavingSession() { model.stopDeviceVoice() }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if !awaitingLaunchChoice { model.shutdown() }
    }

    @objc private func toggleStatusPopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if statusPopover.isShown {
            statusPopover.performClose(sender)
        } else {
            statusPopover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    @objc private func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            let content = SettingsView(model: model)
                .frame(minWidth: 1060, minHeight: 700)
            let controller = NSHostingController(rootView: content)
            let window = NSWindow(contentViewController: controller)
            window.title = "IPRC1000 Adapter"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.setContentSize(NSSize(width: 1160, height: 760))
            window.center()
            window.isReleasedWhenClosed = false
            NotificationCenter.default.addObserver(self, selector: #selector(closingSettings),
                name: NSWindow.willCloseNotification, object: window)
            settingsWindow = window
        }
        statusPopover.performClose(sender)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func requestPermissions(_ sender: Any?) { showSettings(nil); model.showSetup = true }
    @objc private func quit(_ sender: Any?) { NSApp.terminate(nil) }
}

private enum StatusIcon {
    static func make() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let remote = NSBezierPath(
                roundedRect: NSRect(x: 4, y: 0.5, width: 10, height: 13.5),
                xRadius: 5, yRadius: 5
            )
            remote.windingRule = .evenOdd
            for x in [6.0, 10.0] {
                remote.appendRoundedRect(NSRect(x: x, y: 9, width: 2, height: 2.5),
                                         xRadius: 1, yRadius: 1)
            }
            remote.appendOval(in: NSRect(x: 7, y: 3, width: 4, height: 4))
            remote.fill()

            let signal = NSBezierPath()
            signal.move(to: NSPoint(x: 6, y: 15.5))
            signal.curve(to: NSPoint(x: 12, y: 15.5),
                         controlPoint1: NSPoint(x: 7.5, y: 17),
                         controlPoint2: NSPoint(x: 10.5, y: 17))
            signal.lineWidth = 1.5
            signal.lineCapStyle = .round
            signal.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}

@MainActor
private enum RemoteArtwork {
    static let image: NSImage = {
        if let url = Bundle.main.url(forResource: "IPRC1000-Remote", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return NSImage(systemSymbolName: "av.remote.fill", accessibilityDescription: "IPRC1000")
            ?? NSImage(size: NSSize(width: 120, height: 360))
    }()

    static let keyImages: [RemoteKey: NSImage] = Dictionary(
        uniqueKeysWithValues: RemoteKey.allCases.compactMap { key in
            guard let source = image.cgImage(
                forProposedRect: nil,
                context: nil,
                hints: nil
            ), let crop = source.cropping(to: RemoteKeyArtwork.rect(for: key)) else {
                return nil
            }
            return (key, NSImage(cgImage: crop, size: RemoteKeyArtwork.rect(for: key).size))
        }
    )
}

enum RemoteKeyArtwork {
    static let canvasSize = CGSize(width: 350, height: 833)

    static func rect(for key: RemoteKey) -> CGRect {
        switch key {
        case .power: CGRect(x: 205, y: 49, width: 66, height: 66)
        case .back: CGRect(x: 89, y: 188, width: 60, height: 60)
        case .up: CGRect(x: 148, y: 188, width: 60, height: 60)
        case .menu: CGRect(x: 207, y: 188, width: 60, height: 60)
        case .left: CGRect(x: 89, y: 247, width: 60, height: 60)
        case .ok: CGRect(x: 148, y: 247, width: 60, height: 60)
        case .right: CGRect(x: 207, y: 247, width: 60, height: 60)
        case .home: CGRect(x: 89, y: 306, width: 60, height: 60)
        case .down: CGRect(x: 148, y: 306, width: 60, height: 60)
        case .info: CGRect(x: 207, y: 306, width: 60, height: 60)
        case .heart: CGRect(x: 89, y: 391, width: 60, height: 60)
        case .microphone: CGRect(x: 148, y: 391, width: 60, height: 60)
        case .person: CGRect(x: 207, y: 391, width: 60, height: 60)
        case .rewind: CGRect(x: 89, y: 450, width: 60, height: 60)
        case .playPause: CGRect(x: 148, y: 450, width: 60, height: 60)
        case .fastForward: CGRect(x: 207, y: 450, width: 60, height: 60)
        case .volumeUp: CGRect(x: 89, y: 509, width: 60, height: 60)
        case .mute: CGRect(x: 148, y: 509, width: 60, height: 60)
        case .channelUp: CGRect(x: 207, y: 509, width: 60, height: 60)
        case .volumeDown: CGRect(x: 89, y: 568, width: 60, height: 60)
        case .last: CGRect(x: 148, y: 568, width: 60, height: 60)
        case .channelDown: CGRect(x: 207, y: 568, width: 60, height: 60)
        case .unknown16: CGRect(x: 147, y: 725, width: 64, height: 64)
        }
    }
}

private struct RemoteProductImage: View {
    var body: some View {
        Image(nsImage: RemoteArtwork.image)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .accessibilityLabel("IPRC1000 遥控器实物图")
    }
}

private struct RemoteKeyThumbnail: View {
    let key: RemoteKey

    var body: some View {
        Group {
            if let image = RemoteArtwork.keyImages[key] {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                Image(systemName: "button.programmable")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 40, height: 40)
        .padding(3)
        .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }
}

private struct HighlightableRemoteImage: View {
    let highlightedKey: RemoteKey?

    var body: some View {
        GeometryReader { geometry in
            let scale = min(
                geometry.size.width / RemoteKeyArtwork.canvasSize.width,
                geometry.size.height / RemoteKeyArtwork.canvasSize.height
            )
            let imageSize = CGSize(
                width: RemoteKeyArtwork.canvasSize.width * scale,
                height: RemoteKeyArtwork.canvasSize.height * scale
            )
            let origin = CGPoint(
                x: (geometry.size.width - imageSize.width) / 2,
                y: (geometry.size.height - imageSize.height) / 2
            )

            ZStack(alignment: .topLeading) {
                RemoteProductImage().frame(width: geometry.size.width, height: geometry.size.height)
                if let highlightedKey {
                    let rect = RemoteKeyArtwork.rect(for: highlightedKey)
                    RoundedRectangle(cornerRadius: max(5, rect.width * scale * 0.35))
                        .fill(Color.cyan.opacity(0.34))
                        .overlay {
                            RoundedRectangle(cornerRadius: max(5, rect.width * scale * 0.35))
                                .stroke(Color.cyan, lineWidth: 2.5)
                        }
                        .shadow(color: .cyan.opacity(0.85), radius: 9)
                        .frame(width: rect.width * scale, height: rect.height * scale)
                        .position(
                            x: origin.x + rect.midX * scale,
                            y: origin.y + rect.midY * scale
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .animation(.easeOut(duration: 0.14), value: highlightedKey)
        }
        .accessibilityLabel("IPRC1000 遥控器实物图")
        .accessibilityValue(highlightedKey.map { "当前按键：\($0.title)" } ?? "等待按键测试")
    }
}

private struct StatusPopoverView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var mappings: MappingStore
    let openSettings: () -> Void
    let requestPermissions: () -> Void
    let quit: () -> Void

    init(
        model: AppModel,
        openSettings: @escaping () -> Void,
        requestPermissions: @escaping () -> Void,
        quit: @escaping () -> Void
    ) {
        self.model = model
        mappings = model.mappings
        self.openSettings = openSettings
        self.requestPermissions = requestPermissions
        self.quit = quit
    }

    private var configuredCount: Int {
        mappings.values.values.filter { $0.kind != .none }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 30, height: 30)
                Text("IPRC1000 Adapter").font(.title3.bold())
                Spacer()
                Circle().fill(model.hidReady ? .green : .orange).frame(width: 9, height: 9)
                Text(model.hidReady ? "已连接" : "待连接")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(model.hidReady ? .green : .orange)
            }

            HStack(spacing: 18) {
                RemoteProductImage().frame(width: 72, height: 165)
                VStack(alignment: .leading, spacing: 10) {
                    Text("IPRC1000").font(.title2.bold())
                    Label(model.hidStatus, systemImage: model.hidReady ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    Divider()
                    statusLine("按键通道", ready: model.hidReady)
                    statusLine("语音通道", ready: model.voiceReady)
                    Text("\(configuredCount) 个按键已配置")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))

            HStack(spacing: 10) {
                monitorTile("按键", icon: "keyboard", ready: model.hidReady, tint: .blue)
                monitorTile("语音", icon: "waveform", ready: model.voiceReady, tint: .purple)
                monitorTile("映射", icon: "switch.2", ready: configuredCount > 0, tint: .cyan)
            }

            HStack(spacing: 10) {
                Image(systemName: "waveform.path.ecg").foregroundStyle(.blue)
                Text("当前操作").font(.caption).foregroundStyle(.secondary)
                Text(model.lastKey == "—" ? "等待遥控器输入" : model.lastKey)
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            .padding(12)
            .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

            HStack {
                Button("打开设置", action: openSettings).buttonStyle(.borderedProminent)
                Button("设置向导", action: requestPermissions)
                Button(model.stoppingAudio ? "正在停止…" : model.deviceAudioEnabled ? "停止语音" : "开启语音") {
                    if model.deviceAudioEnabled { model.stopDeviceAudio() } else { model.startDeviceVoice() }
                }.disabled(!model.permissionsReady || model.stoppingAudio || model.testingKeys)
                Spacer()
                Button("退出", action: quit).foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(width: 390)
        .background(
            LinearGradient(
                colors: [Color.blue.opacity(0.12), Color.cyan.opacity(0.05), Color.clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    private func statusLine(_ title: String, ready: Bool) -> some View {
        HStack(spacing: 7) {
            Circle().fill(ready ? .green : .orange).frame(width: 7, height: 7)
            Text(title).font(.caption.weight(.medium))
            Spacer()
            Text(ready ? "在线" : "未就绪").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func monitorTile(_ title: String, icon: String, ready: Bool, tint: Color) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.title3).foregroundStyle(tint)
            Text(title).font(.caption.weight(.semibold))
            Text(ready ? "ON" : "OFF")
                .font(.caption2.bold()).foregroundStyle(ready ? .green : .secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

private enum SettingsSection: String, CaseIterable, Identifiable {
    case overview = "总览"
    case remote = "遥控器"
    case mapping = "按键映射"
    case voice = "语音输入"
    case general = "通用"
    case diagnostics = "诊断"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .remote: "av.remote"
        case .mapping: "switch.2"
        case .voice: "mic"
        case .general: "gearshape"
        case .diagnostics: "waveform.path.ecg"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var mappings: MappingStore
    @State private var gesture: MappingStore.Gesture = .single
    @State private var editingKey: RemoteKey?
    @State private var editingVoiceShortcut = false
    @State private var section: SettingsSection = .overview
    @State private var mappingSearch = ""
    @State private var profileName = ""
    @State private var renamingProfileID: UUID?
    @State private var message: String?

    init(model: AppModel) {
        self.model = model
        mappings = model.mappings
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(nsColor: .windowBackgroundColor),
                    Color.blue.opacity(0.11),
                    Color.orange.opacity(0.06)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            HStack(spacing: 0) {
                sidebar
                Divider().opacity(0.55)
                detailView
            }
        }
        .sheet(isPresented: $model.showSetup) { SetupGuide(model: model) }
        .sheet(item: $editingKey) { key in
            KeyboardPickerView(
                remoteKey: key,
                current: mappings.binding(key, for: gesture)
            ) { binding in
                mappings.set(binding, key: key, gesture: gesture)
            }
        }
        .sheet(isPresented: $editingVoiceShortcut) {
            KeyboardPickerView(remoteKey: .microphone, current: model.externalShortcut) {
                model.externalShortcut = $0
            }
        }
        .alert("重命名配置组", isPresented: Binding(
            get: { renamingProfileID != nil },
            set: { if !$0 { renamingProfileID = nil } }
        )) {
            TextField("配置组名称", text: $profileName)
            Button("取消", role: .cancel) { renamingProfileID = nil }
            Button("确定") { renameProfile() }
                .disabled(profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("按键配置", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) { Button("好") { message = nil } } message: { Text(message ?? "") }
    }

    private var configuredCount: Int {
        mappings.values.values.filter { $0.kind != .none }.count
    }

    private var sidebar: some View {
        VStack(spacing: 18) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 28, height: 28)
                Text("IPRC1000 Adapter").font(.headline)
                Spacer()
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 6) {
                ForEach(SettingsSection.allCases) { item in
                    Button {
                        section = item
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: item.icon)
                                .font(.system(size: 17, weight: .semibold))
                            Text(item.rawValue).font(.caption)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(section == item ? .blue : .secondary)
                        .background(
                            section == item ? Color.blue.opacity(0.13) : .clear,
                            in: RoundedRectangle(cornerRadius: 13)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(spacing: 12) {
                HighlightableRemoteImage(highlightedKey: model.lastRemoteKey)
                    .frame(maxHeight: 470)
                    .shadow(color: .black.opacity(0.18), radius: 16, y: 10)
                Text("IPRC1000").font(.title2.bold())
                Text(model.lastRemoteKey.map { "已检测：\($0.title)" } ?? "按下遥控器按键进行测试")
                    .font(.caption)
                    .foregroundStyle(model.lastRemoteKey == nil ? Color.secondary : Color.cyan)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 8) {
                Circle().fill(model.hidReady ? .green : .orange).frame(width: 8, height: 8)
                Text(model.hidReady ? "按键通道在线" : "等待遥控器连接")
                    .font(.caption.weight(.medium))
                Spacer()
            }
            .padding(11)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(.top, 34)
        .padding(.horizontal, 18)
        .padding(.bottom, 18)
        .frame(width: 340)
        .background(.ultraThinMaterial)
    }

    private var detailView: some View {
        VStack(alignment: .leading, spacing: 20) {
            switch section {
            case .overview:
                pageHeader("功能总览", subtitle: "遥控器与适配功能的实时状态", icon: "slider.horizontal.3")
            case .remote:
                pageHeader("遥控器", subtitle: "蓝牙配对、按键测试和独占接管", icon: "av.remote")
            case .mapping:
                pageHeader("按键映射", subtitle: "每个配置组独立保存按键动作", icon: "switch.2")
            case .voice:
                pageHeader("语音输入", subtitle: "选择输入工具、调整音量并试说", icon: "mic")
            case .general:
                pageHeader("通用设置", subtitle: "系统权限、按需服务与软件更新", icon: "gearshape")
            case .diagnostics:
                pageHeader("连接诊断", subtitle: "查看按键、蓝牙语音与虚拟麦克风状态", icon: "waveform.path.ecg")
            }

            switch section {
            case .overview:
                ScrollView { overviewView }
            case .remote:
                ScrollView { RemoteConnection(model: model, guided: false) }
            case .mapping:
                mappingView
            case .voice:
                ScrollView { voiceSettings }
            case .general:
                ScrollView { GeneralSettings(model: model) }
            case .diagnostics:
                ScrollView { diagnosticsView }
            }
        }
        .padding(.top, 42)
        .padding(.horizontal, 28)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var overviewView: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Button("设置向导") { model.showSetup = true }
                Spacer()
                Button("语音设置") { section = .voice }
                Button(model.stoppingAudio ? "正在停止…" : model.deviceAudioEnabled ? "停止语音" : "开启语音输入") {
                    if model.deviceAudioEnabled { model.stopDeviceAudio() } else { model.startDeviceVoice() }
                }.buttonStyle(.borderedProminent).disabled(!model.permissionsReady || model.stoppingAudio || model.testingKeys)
            }
            PermissionRows(model: model)
            MicReadiness(model: model)
            ReleaseCheck(update: model.update)
            Text(model.deviceVoiceStatus).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 16) {
                dashboardCard(
                    "设备连接", icon: "av.remote.fill", tint: .green,
                    status: model.hidReady ? "IPRC1000 在线" : "等待连接",
                    detail: model.hidStatus, ready: model.hidReady
                )
                dashboardCard(
                    "按键映射", icon: "switch.2", tint: .blue,
                    status: "\(configuredCount) 个按键已配置",
                    detail: "支持单键、组合键与媒体键", ready: configuredCount > 0
                )
                dashboardCard(
                    "遥控器语音", icon: "waveform", tint: .orange,
                    status: model.voiceReady ? "正在接收音频" : (model.deviceAudioEnabled ? "等待说话" : "语音未开启"),
                    detail: model.voiceStatus, ready: model.voiceReady
                )
                dashboardCard(
                    "输入与权限", icon: "checkmark.shield.fill", tint: .purple,
                    status: model.permissionsReady ? "输入监控和辅助功能已允许" : "需要检查权限",
                    detail: "仅拦截 IPRC1000，不影响其他键盘", ready: model.permissionsReady
                )
            }

            HStack(spacing: 12) {
                Image(systemName: "waveform.path.ecg").foregroundStyle(.blue)
                Text("当前操作").foregroundStyle(.secondary)
                Text(model.lastKey == "—" ? "等待遥控器输入" : model.lastKey).fontWeight(.semibold)
                Spacer()
                if model.lastKey != "—" {
                    Text("已检测")
                        .font(.caption.bold()).foregroundStyle(.green)
                }
            }
            .padding(16)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var mappingView: some View {
        VStack(alignment: .leading, spacing: 14) {
            mappingToolbar
            HStack {
                Picker("动作", selection: $gesture) {
                    ForEach(MappingStore.Gesture.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).frame(width: 240)
                Spacer()
                Menu("应用关联") {
                    Button("选择应用并关联当前组…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.applicationBundle]
                        panel.directoryURL = URL(fileURLWithPath: "/Applications")
                        if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier {
                            mappings.assign(id, to: mappings.activeProfileID)
                        }
                    }
                    ForEach(mappings.appProfiles.keys.sorted(), id: \.self) { id in
                        Button("解除 \(id) · \(mappings.profile(for: id)?.name ?? "")") {
                            mappings.assign(id, to: nil)
                        }
                    }
                }.fixedSize()
            }

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(filteredRemoteKeys.filter { gesture == .single || ($0 != .microphone && $0 != .unknown16) }) { key in
                        Button {
                            if key != .unknown16 { editingKey = key }
                        } label: {
                            HStack(spacing: 14) {
                                RemoteKeyThumbnail(key: key)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(key.title).fontWeight(.semibold)
                                    Text(String(format: "HID 0x%02X", key.rawValue))
                                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(key == .unknown16 ? "切换到下一配置组" : mappings.binding(key, for: gesture).title)
                                    .font(.system(.body, design: .rounded).weight(.medium))
                                    .lineLimit(1).foregroundStyle(.primary)
                                Image(systemName: key == .unknown16 ? "arrow.triangle.2.circlepath" : "chevron.right")
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 13))
                            .overlay {
                                RoundedRectangle(cornerRadius: 13)
                                    .stroke(
                                        model.lastRemoteKey == key ? Color.cyan : Color.clear,
                                        lineWidth: 2
                                    )
                            }
                        }
                        .buttonStyle(.plain)
                        .allowsHitTesting(key != .unknown16)
                    }
                }
                .padding(.vertical, 2)
            }
            if filteredRemoteKeys.isEmpty {
                ContentUnavailableView("没有匹配的按键", systemImage: "magnifyingglass", description: Text("请尝试其他关键词"))
            }

            profileTabs
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var mappingToolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label(mappings.activeProfile?.name ?? "配置组", systemImage: "square.stack.3d.up.fill")
                    .lineLimit(1)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.blue)

                Spacer()

                Button { importConfiguration() } label: {
                    Label("导入", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                Button { exportConfiguration() } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
                Button("恢复默认") { mappings.reset() }
                    .buttonStyle(.bordered)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索按键、HID 或动作", text: $mappingSearch)
                    .textFieldStyle(.plain)
                if !mappingSearch.isEmpty {
                    Button { mappingSearch = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.22)) }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var profileTabs: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(mappings.profiles) { profile in
                        Button {
                            mappings.selectProfile(profile.id)
                        } label: {
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(profile.id == mappings.activeProfileID ? Color.blue : Color.secondary.opacity(0.35))
                                    .frame(width: 7, height: 7)
                                Text(profile.name).lineLimit(1)
                            }
                            .font(.callout.weight(profile.id == mappings.activeProfileID ? .semibold : .regular))
                            .foregroundStyle(profile.id == mappings.activeProfileID ? Color.blue : Color.primary)
                            .padding(.horizontal, 13)
                            .frame(height: 34)
                            .background(
                                profile.id == mappings.activeProfileID ? Color.blue.opacity(0.13) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 9)
                            )
                        }
                        .buttonStyle(.plain)
                        .simultaneousGesture(TapGesture(count: 2).onEnded {
                            beginRenaming(profile)
                        })
                        .help("单击切换，双击重命名")
                    }
                }
            }

            Divider().frame(height: 24)

            Button { mappings.addProfile() } label: {
                Image(systemName: "plus").frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless)
            .help("复制当前映射并新建配置组")

            Button(role: .destructive) { mappings.deleteActiveProfile() } label: {
                Image(systemName: "minus").frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless)
            .disabled(mappings.profiles.count == 1)
            .help("删除当前配置组")
        }
        .padding(8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.2)) }
    }

    private var filteredRemoteKeys: [RemoteKey] {
        let query = mappingSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return RemoteKey.allCases }
        return RemoteKey.allCases.filter { key in
            let hid = String(format: "HID 0x%02X", key.rawValue)
            return key.title.localizedCaseInsensitiveContains(query)
                || hid.localizedCaseInsensitiveContains(query)
                || (key == .unknown16 && "切换到下一配置组".localizedCaseInsensitiveContains(query))
                || (mappings.values[key] ?? .none).title.localizedCaseInsensitiveContains(query)
        }
    }

    private func beginRenaming(_ profile: MappingStore.Profile) {
        mappings.selectProfile(profile.id)
        profileName = profile.name
        renamingProfileID = profile.id
    }

    private func renameProfile() {
        if let renamingProfileID { mappings.renameProfile(renamingProfileID, to: profileName) }
        renamingProfileID = nil
    }

    private func exportConfiguration() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "IPRC1000-\(mappings.activeProfile?.name ?? "配置组").json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try mappings.exportActiveProfileData().write(to: url, options: .atomic)
            message = "已导出“\(mappings.activeProfile?.name ?? "当前配置组")”。"
        } catch { message = "导出失败：\(error.localizedDescription)" }
    }

    private func importConfiguration() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try mappings.importIntoActiveProfile(Data(contentsOf: url))
            message = "已导入到“\(mappings.activeProfile?.name ?? "当前配置组")”。"
        } catch { message = "导入失败：\(error.localizedDescription)" }
    }

    private var diagnosticsView: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                diagnosticCard("按键通道", message: model.hidStatus, ready: model.hidReady, icon: "keyboard")
                diagnosticCard("语音通道", message: model.voiceStatus, ready: model.voiceReady, icon: "mic.fill")
            }

            VStack(alignment: .leading, spacing: 12) {
                Label("设备接管", systemImage: "av.remote.fill").font(.headline)
                HStack {
                    Button("启用独占按键适配") { model.startKeyboardAdaptation() }
                        .disabled(model.deviceVoiceActive || !model.permissionsReady)
                    Button("停止接管") { model.stopDeviceVoice() }
                }
                Text("仅接管目标遥控器按键。语音无需 PacketLogger 或蓝牙描述文件，可在通用设置中注册按需服务。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))

            VStack(alignment: .leading, spacing: 12) {
                Label("蓝牙语音", systemImage: "mic.fill").font(.headline)
                HStack {
                    Button("启用蓝牙语音输入") { model.startDeviceVoice() }
                        .disabled(model.deviceAudioEnabled || !model.permissionsReady)
                    Button("停止语音") { model.stopDeviceAudio() }
                        .disabled(!model.deviceAudioEnabled || model.stoppingAudio)
                    Button("重试音频接收") { model.retryDeviceAudio() }
                        .disabled(!model.deviceAudioEnabled || model.stoppingAudio)
                }
                #if DEBUG
                Button("验证免描述文件接收（限时5分钟）") { model.startScopedDeviceVoice() }
                    .disabled(model.deviceAudioEnabled || !model.permissionsReady)
                #endif
                Text("启用语音期间临时开启本机蓝牙诊断，仅处理目标遥控器音频；不写抓包文件，停止语音或退出后恢复。正常输入持续到主动停止。")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("详细诊断") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(model.deviceVoiceStatus)
                        Text(model.voiceInputDiagnostics).monospacedDigit()
                    }
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                }
                HStack {
                    Label("实时麦克风电平", systemImage: "waveform")
                        .font(.headline).foregroundStyle(.purple)
                    Spacer()
                    Text(model.voiceReady ? "LIVE" : "IDLE")
                        .font(.caption.bold()).foregroundStyle(model.voiceReady ? .green : .secondary)
                }
                ProgressView(value: Double(model.voiceLevel), total: 1).tint(.purple)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))

        }
    }

    private var voiceSettings: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Label("输入方式", systemImage: "text.cursor").font(.headline)
                Picker("识别方式", selection: $model.inputProvider) {
                    ForEach(VoiceInputProvider.allCases) { provider in
                        Text(provider.title).tag(provider)
                    }
                }
                if model.inputProvider == .externalIME {
                    VStack(alignment: .leading, spacing: 8) {
                        Button("输入法快捷键：\(model.externalShortcut.title)") { editingVoiceShortcut = true }
                        Toggle("松开时再次发送（开关式快捷键）", isOn: $model.externalShortcutToggles)
                    }
                    WeChatGuide()
                    Text("微信麦克风请选择“自动检测”。说话时临时切换输入源与虚拟麦克风，音频排空后恢复默认麦克风和原输入源。外部服务是否联网由该输入法决定。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("停用输入") { model.stopVoiceInput() }
                    if model.inputProvider != .microphoneOnly { Button("打开浏览器测试光标输入") { model.testCursorInput() } }
                }
                Text(model.transcriptionStatus).font(.caption)
                Text(model.cursorInputStatus).font(.callout).textSelection(.enabled)
                if !model.transcript.isEmpty {
                    Text(model.transcript).font(.body).textSelection(.enabled)
                }
            }
            .padding(16)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))

            if model.inputProvider != .systemSpeech { MicReadiness(model: model) }
            VoiceTest(model: model)
            DisclosureGroup("使用方式") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. 保持本 App 在菜单栏运行。")
                    Text("2. 仅使用按键时，点击“启用独占按键适配”。语音输入先选择识别方式，再点击“启用蓝牙语音输入”。")
                    Text("3. 点击目标输入框，按住遥控器麦克风键说话，松开结束。微信语音输入的麦克风使用“自动检测”。")
                    Text("如仅用于通话或录音，请把目标软件的麦克风选为“IPRC1000 Mic”（旧版为 BlackHole 2ch）。")
                    Text("不要同时把系统扬声器输出设为虚拟麦克风，否则你会听不到声音；如需监听，请另建多输出设备。")
                        .foregroundStyle(.orange)
                }
                    .font(.callout)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func pageHeader<Trailing: View>(
        _ title: String,
        subtitle: String,
        icon: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 28, weight: .bold, design: .rounded))
                Text(subtitle).foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
            Image(systemName: icon)
                .font(.title2).foregroundStyle(.blue)
                .frame(width: 42, height: 42)
                .background(Color.blue.opacity(0.1), in: Circle())
        }
    }

    private func pageHeader(_ title: String, subtitle: String, icon: String) -> some View {
        pageHeader(title, subtitle: subtitle, icon: icon) { EmptyView() }
    }

    private func dashboardCard(
        _ title: String,
        icon: String,
        tint: Color,
        status: String,
        detail: String,
        ready: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: icon).font(.title3).foregroundStyle(tint)
                    .frame(width: 34, height: 34)
                    .background(tint.opacity(0.12), in: Circle())
                Text(title).font(.headline)
                Spacer()
                Circle().fill(ready ? .green : .orange).frame(width: 8, height: 8)
            }
            Text(status).font(.title3.weight(.semibold))
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
        }
        .padding(18)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.18))
        }
    }

    private func diagnosticCard(
        _ title: String,
        message: String,
        ready: Bool,
        icon: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: icon).font(.title2).foregroundStyle(ready ? .green : .orange)
                Text(title).font(.headline)
                Spacer()
                Text(ready ? "ONLINE" : "CHECK")
                    .font(.caption.bold()).foregroundStyle(ready ? .green : .orange)
            }
            Text(message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct KeyboardPickerView: View {
    let remoteKey: RemoteKey
    let onSave: (KeyBinding) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: KeyBinding
    @State private var modifiers: Set<KeyModifier>

    init(remoteKey: RemoteKey, current: KeyBinding, onSave: @escaping (KeyBinding) -> Void) {
        self.remoteKey = remoteKey
        self.onSave = onSave
        _draft = State(initialValue: current)
        _modifiers = State(initialValue: current.modifiers)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("设置“\(remoteKey.title)”").font(.title2.bold())
                    Text("修饰键可单独保存，也可继续选择一个主键组成组合键。")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(draft.title)
                    .font(.system(.title3, design: .rounded).bold())
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                Text("标准全尺寸 Mac 键盘").font(.headline)
                Spacer()
                Button("清除修饰键") {
                    modifiers.removeAll()
                    updateDraftModifiers()
                }
                .disabled(modifiers.isEmpty)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    standardKeyboard

                    VStack(alignment: .leading, spacing: 8) {
                        Text("媒体键").font(.headline)
                        HStack(spacing: 8) {
                            mediaButton(.playPause, symbol: "playpause.fill")
                            mediaButton(.previousTrack, symbol: "backward.end.fill")
                            mediaButton(.nextTrack, symbol: "forward.end.fill")
                            mediaButton(.volumeDown, symbol: "speaker.wave.1.fill")
                            mediaButton(.volumeUp, symbol: "speaker.wave.3.fill")
                            mediaButton(.mute, symbol: "speaker.slash.fill")
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Divider()
            HStack {
                Button("不执行") {
                    onSave(.none)
                    dismiss()
                }
                Spacer()
                Button("取消") { dismiss() }
                Button("保存映射") {
                    onSave(draft)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.kind == .none)
            }
        }
        .frame(minWidth: 960, minHeight: 610)
        .padding(20)
    }

    private var standardKeyboard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
                keyButton(MacKey(53, "Esc", width: 1.25))
                keyGroup([MacKey(122, "F1"), MacKey(120, "F2"), MacKey(99, "F3"), MacKey(118, "F4")])
                keyGroup([MacKey(96, "F5"), MacKey(97, "F6"), MacKey(98, "F7"), MacKey(100, "F8")])
                keyGroup([MacKey(101, "F9"), MacKey(109, "F10"), MacKey(103, "F11"), MacKey(111, "F12")])
                keyGroup([MacKey(105, "F13"), MacKey(107, "F14"), MacKey(113, "F15"), MacKey(106, "F16")])
                keyGroup([MacKey(64, "F17"), MacKey(79, "F18"), MacKey(80, "F19"), MacKey(90, "F20")])
            }

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    keyRow([MacKey(50, "`"), MacKey(18, "1"), MacKey(19, "2"), MacKey(20, "3"), MacKey(21, "4"), MacKey(23, "5"), MacKey(22, "6"), MacKey(26, "7"), MacKey(28, "8"), MacKey(25, "9"), MacKey(29, "0"), MacKey(27, "-"), MacKey(24, "="), MacKey(51, "⌫", width: 1.7)])
                    keyRow([MacKey(48, "Tab", width: 1.45), MacKey(12, "Q"), MacKey(13, "W"), MacKey(14, "E"), MacKey(15, "R"), MacKey(17, "T"), MacKey(16, "Y"), MacKey(32, "U"), MacKey(34, "I"), MacKey(31, "O"), MacKey(35, "P"), MacKey(33, "["), MacKey(30, "]"), MacKey(42, "\\", width: 1.25)])
                    keyRow([MacKey(57, "Caps", width: 1.75), MacKey(0, "A"), MacKey(1, "S"), MacKey(2, "D"), MacKey(3, "F"), MacKey(5, "G"), MacKey(4, "H"), MacKey(38, "J"), MacKey(40, "K"), MacKey(37, "L"), MacKey(41, ";"), MacKey(39, "'"), MacKey(36, "Return", width: 2.0)])
                    HStack(spacing: 5) {
                        modifierButton(.shift, label: "⇧ Shift", width: 2.05)
                        keyRow([MacKey(6, "Z"), MacKey(7, "X"), MacKey(8, "C"), MacKey(9, "V"), MacKey(11, "B"), MacKey(45, "N"), MacKey(46, "M"), MacKey(43, ","), MacKey(47, "."), MacKey(44, "/")])
                        modifierButton(.shift, label: "⇧", width: 2.05)
                    }
                    HStack(spacing: 5) {
                        modifierButton(.function, label: "fn")
                        modifierButton(.control, label: "⌃ Ctrl")
                        modifierButton(.option, label: "⌥ Option", width: 1.35)
                        modifierButton(.command, label: "⌘ Command", width: 1.55)
                        keyButton(MacKey(49, "空格", width: 5.1))
                        modifierButton(.command, label: "⌘", width: 1.2)
                        modifierButton(.option, label: "⌥", width: 1.2)
                    }
                }

                VStack(spacing: 5) {
                    keyRow([MacKey(114, "Help"), MacKey(115, "Home"), MacKey(116, "Page ↑")])
                    keyRow([MacKey(117, "⌦"), MacKey(119, "End"), MacKey(121, "Page ↓")])
                    Color.clear.frame(height: 32)
                    keyRow([MacKey(126, "↑")])
                    keyRow([MacKey(123, "←"), MacKey(125, "↓"), MacKey(124, "→")])
                }

                VStack(spacing: 5) {
                    keyRow([MacKey(71, "Clear"), MacKey(81, "="), MacKey(75, "/"), MacKey(67, "*")])
                    keyRow([MacKey(89, "7"), MacKey(91, "8"), MacKey(92, "9"), MacKey(78, "-")])
                    keyRow([MacKey(86, "4"), MacKey(87, "5"), MacKey(88, "6"), MacKey(69, "+")])
                    keyRow([MacKey(83, "1"), MacKey(84, "2"), MacKey(85, "3"), MacKey(76, "Enter")])
                    keyRow([MacKey(82, "0", width: 2.1), MacKey(65, "."), MacKey(76, "Enter")])
                }
            }
        }
        .padding(14)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func keyGroup(_ keys: [MacKey]) -> some View {
        HStack(spacing: 5) { ForEach(keys) { keyButton($0) } }
            .padding(.leading, 7)
    }

    private func keyRow(_ keys: [MacKey]) -> some View {
        HStack(spacing: 5) { ForEach(keys) { keyButton($0) } }
    }

    private func keyButton(_ key: MacKey) -> some View {
        Button {
            draft = .keyboard(key.keyCode, modifiers: modifiers)
        } label: {
            keyCap(key.label, width: key.width, selected: isSelected(key))
        }
        .buttonStyle(.plain)
    }

    private func modifierButton(_ modifier: KeyModifier, label: String, width: CGFloat = 1) -> some View {
        Button { toggle(modifier) } label: {
            keyCap(label, width: width, selected: modifiers.contains(modifier))
        }
        .buttonStyle(.plain)
    }

    private func keyCap(_ label: String, width: CGFloat, selected: Bool) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: 32 * width, height: 31)
            .background(
                selected ? Color.accentColor.opacity(0.22) : Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: 5)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .stroke(selected ? Color.accentColor : Color.secondary.opacity(0.35))
            }
    }

    private func mediaButton(_ key: MediaKey, symbol: String) -> some View {
        Button {
            modifiers.removeAll()
            draft = .media(key)
        } label: {
            Label(key.title, systemImage: symbol)
        }
        .buttonStyle(.bordered)
        .tint(draft.mediaKey == key ? .accentColor : .secondary)
    }

    private func isSelected(_ key: MacKey) -> Bool {
        draft.kind == .keyboard && draft.keyCode == key.keyCode
    }

    private func toggle(_ modifier: KeyModifier) {
        if modifiers.contains(modifier) {
            modifiers.remove(modifier)
        } else {
            modifiers.insert(modifier)
        }
        updateDraftModifiers()
    }

    private func updateDraftModifiers() {
        if draft.kind == .keyboard, let keyCode = draft.keyCode {
            draft = .keyboard(keyCode, modifiers: modifiers)
        } else if draft.kind != .media {
            draft = modifiers.isEmpty ? .none : .modifierOnly(modifiers)
        } else if !modifiers.isEmpty {
            draft = .modifierOnly(modifiers)
        }
    }
}
