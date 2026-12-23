import SwiftUI
import CoreBluetooth
import Speech

struct PermissionRows: View {
    @State private var demo: GuidedPermission?
    @ObservedObject var model: AppModel

    var body: some View {
        GroupBox {
            VStack(spacing: 12) {
                row("输入监控", "接收遥控器按键", model.listeningAllowed, model.requestMonitoring, guide: .monitoring)
                Divider()
                row("辅助功能", "发送快捷键和保护唤醒按键", model.accessibilityAllowed, model.requestAccessibility, guide: .accessibility)
                if model.bluetoothAccess == .denied || model.bluetoothAccess == .restricted {
                    Divider()
                    row("蓝牙", "允许访问蓝牙设备", false) { model.openPrivacy("Bluetooth") }
                }
            }.padding(8)
        }
    }

    private func row(_ name: String, _ reason: String, _ allowed: Bool, _ request: @escaping () -> Void,
                     guide: GuidedPermission? = nil) -> some View {
        HStack {
            Image(systemName: allowed ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(allowed ? .green : .orange)
            Text(name).bold()
            Text(reason).foregroundStyle(.secondary)
            Spacer()
            if let guide {
                Button { demo = guide } label: {
                    Label("动画演示", systemImage: "play.circle")
                }
                .buttonStyle(.link)
                .popover(isPresented: Binding(get: { demo == guide }, set: { if !$0 { demo = nil } })) {
                    PermissionDemo(permission: guide).padding(16)
                }
            }
            if allowed { Text("已允许").foregroundStyle(.secondary) }
            else { Button("前往授权", action: request) }
        }
    }
}

struct VoiceTest: View {
    @ObservedObject var model: AppModel
    @State private var text = ""
    var resetGuide: () -> Void = {}
    @State private var baseline = 0
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(model.inputProvider.title, systemImage: "mic.fill").font(.headline)
                Spacer()
                if model.stoppingAudio { ProgressView("正在停止语音") }
                else if model.deviceAudioEnabled {
                    Button("停止语音") { model.stopDeviceAudio() }
                    if !model.inputEnabled {
                        Button("重新启用输入") { model.enableTranscription() }
                    }
                } else {
                    Button("开启语音输入") { model.startDeviceVoice() }
                        .buttonStyle(.borderedProminent).disabled(!model.permissionsReady)
                }
            }
            Text(model.deviceVoiceStatus).font(.callout)
            Text(model.inputProvider == .systemSpeech ? model.transcriptionStatus : model.cursorInputStatus)
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Text("麦克风增益")
                Slider(value: $model.gain, in: 0.5...3, step: 0.1)
                Text(String(format: "%.1f×", model.gain)).monospacedDigit()
            }
            ProgressView(value: Double(model.voiceLevel)).tint(.green)
            Text(model.signalCount > baseline ? "本次已检测到声音" : "按住麦克风说一句话，松开结束")
            if model.inputProvider == .externalIME {
                TextField("先点这里，再按住遥控器麦克风", text: $text, axis: .vertical)
                    .lineLimit(2...4).textFieldStyle(.roundedBorder).focused($focused)
                if !text.isEmpty { Text("输入框已有文字，请确认内容正确。") }
            } else if model.inputProvider == .systemSpeech {
                Text(model.transcript.isEmpty ? "本机转写结果将显示在这里" : model.transcript)
                    .textSelection(.enabled)
                if model.speechAccess == .denied || model.speechAccess == .restricted {
                    Button("打开语音识别权限") { model.openPrivacy("SpeechRecognition") }
                }
            }
            Button("重新测试") {
                resetGuide()
                baseline = model.signalCount
                text = ""
                model.transcript = ""
                focused = true
            }
        }
        .onAppear { baseline = model.signalCount; model.transcript = "" }
        .onChange(of: model.inputEnabled) { _, enabled in
            focused = enabled
            if !enabled { text = ""; baseline = model.signalCount; resetGuide() }
        }
        .padding(16).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct SetupGuide: View {
    @ObservedObject var model: AppModel
    enum Step: String {
        case purpose = "选择用途", permissions = "系统权限", remote = "连接遥控器"
        case mic = "虚拟麦克风", voice = "语音配置", test = "试说一句", finish = "完成设置"
    }
    static func steps(for provider: VoiceInputProvider?) -> [Step] {
        var result: [Step] = [.purpose, .permissions, .remote]
        if let provider {
            if provider != .systemSpeech { result.append(.mic) }
            if provider != .microphoneOnly { result.append(.voice) }
            result.append(.test)
        }
        return result + [.finish]
    }

    @AppStorage("unfinishedSetupPurpose") private var unfinishedPurpose = ""
    @State private var step: Step = .purpose
    @State private var keysOnly = false
    @State private var editingShortcut = false
    @State private var keyBaseline = 0
    @State private var audioBaseline = 0
    @State private var confirmed = false
    private var steps: [Step] { Self.steps(for: keysOnly ? nil : model.inputProvider) }
    private var index: Int { steps.firstIndex(of: step) ?? 0 }
    private var blocker: String? {
        if step == .purpose { return nil }
        if !model.permissionsReady { return "请先允许输入监控和辅助功能" }
        if step == .permissions { return nil }
        if step == .remote {
            return model.hidReady && model.keyCount > keyBaseline ? nil : "连接后按一次方向键"
        }
        if steps.contains(.mic) && !model.micReady {
            return model.micPhase == .checking ? "正在验证音频回调…" : "请先检查虚拟麦克风"
        }
        if step == .voice && model.inputProvider == .externalIME {
            if model.externalShortcut.kind != .keyboard { return "请选择键盘快捷键" }
            if model.externalShortcut.isFunctionOnly && !model.weTypeEnabled { return "请先添加微信输入法" }
        }
        if step == .test || step == .finish {
            if !model.hidReady { return "请重新连接遥控器" }
            if !keysOnly {
                if !model.inputEnabled { return "请先开启语音输入" }
                if model.signalCount <= audioBaseline { return "请按住麦克风试说一句" }
                if !confirmed { return "请确认试说效果" }
            }
        }
        return nil
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
            Text("IPRC1000").font(.headline).padding(.bottom, 10)
            ForEach(Array(steps.enumerated()), id: \.element) { position, item in
                Button {
                    if position < index { step = item }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: position < index ? "checkmark.circle.fill" : "\(position + 1).circle")
                            .foregroundStyle(position < index ? Color.green : Color.secondary)
                        Text(item.rawValue).fontWeight(item == step ? .semibold : .regular)
                    }
                    .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                    .background(item == step ? Color.accentColor.opacity(0.14) : .clear,
                                in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(position > index)
                .accessibilityValue(item == step ? "当前步骤" : position < index ? "可返回" : "未开始")
            }
            Spacer()
        }.padding(18).frame(width: 176).background(.thinMaterial)
    }

    var body: some View {
        HStack(spacing: 0) {
            navigation
            Divider()
            page
        }
        .frame(width: 824, height: 560)
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(step.rawValue).font(.title.bold())
                Spacer()
                Text("第 \(index + 1) 步，共 \(steps.count) 步").foregroundStyle(.secondary)
            }
            ProgressView(value: Double(index + 1), total: Double(steps.count))
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if step == .finish {
                        Label("请确认使用效果", systemImage: "checklist").font(.headline)
                        Text(model.permissionsReady ? "输入监控和辅助功能已允许" : "仍有权限未开启")
                        Text(model.keyCount > keyBaseline ? "已收到遥控器按键" : "尚未收到测试按键")
                        if steps.contains(.mic) { Label(model.micStatus, systemImage: "mic") }
                        if !keysOnly {
                            Text(model.signalCount > audioBaseline ? "已收到本次试说音频" : "尚未收到试说音频")
                            Text(confirmed ? "已确认测试效果" : "尚未确认试说效果")
                        }
                        Text("关闭窗口后，应用会保留在菜单栏。可随时从总览重新运行向导。")
                    } else {
                        content
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(step)
            Divider()
            HStack {
                Button("稍后设置") { unfinishedPurpose = ""; model.showSetup = false }
                if let blocker {
                    Text(blocker).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if index > 0 { Button("上一步") { step = steps[index - 1] } }
                Button(step == .finish ? "完成" : "下一步") {
                    if step == .finish {
                        unfinishedPurpose = ""
                        UserDefaults.standard.set(true, forKey: "setupCompleted")
                        model.showSetup = false
                    } else {
                        if step == .purpose && keysOnly && model.deviceAudioEnabled { model.stopDeviceAudio() }
                        let next = steps[index + 1]
                        step = next
                    }
                }.buttonStyle(.borderedProminent).disabled(blocker != nil)
            }
        }
        .padding(26)
        .onAppear {
            model.refreshPermissions()
            // A system permission prompt or driver repair may require a restart.
            // Restore the choice, but never carry over old key or audio test results.
            if step == .purpose && !unfinishedPurpose.isEmpty {
                keysOnly = unfinishedPurpose == "keys"
                step = model.permissionsReady ? .remote : .permissions
            }
        }
        .onChange(of: step) { _, current in
            if current == .remote { keyBaseline = model.keyCount }
            if current == .test { audioBaseline = model.signalCount; confirmed = false }
            if current == .permissions { unfinishedPurpose = keysOnly ? "keys" : model.inputProvider.rawValue }
            if current == .purpose { unfinishedPurpose = "" }
        }
        .onChange(of: model.hidReady) { _, ready in
            if !ready {
                confirmed = false
                audioBaseline = model.signalCount
                if step == .remote { keyBaseline = model.keyCount }
            }
        }
        .onChange(of: model.inputProvider) { _, _ in
            confirmed = false
            audioBaseline = model.signalCount
            if !steps.contains(step) { step = .purpose }
        }
        .sheet(isPresented: $editingShortcut) {
            KeyboardPickerView(remoteKey: .microphone, current: model.externalShortcut) {
                model.externalShortcut = $0
            }
        }
        .onDisappear { model.permissionGuide.close(); model.testingKeys = false }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .purpose:
            Text("用 IPRC1000 控制 Mac，或按住麦克风说话。")
            Picker("使用方式", selection: Binding(get: {
                keysOnly ? "keys" : model.inputProvider.rawValue
            }, set: { choice in
                keysOnly = choice == "keys"
                if let provider = VoiceInputProvider(rawValue: choice), provider != model.inputProvider {
                    model.inputProvider = provider
                }
            })) {
                Text("仅按键映射").tag("keys")
                Text("仅虚拟麦克风 · 通话或录音").tag(VoiceInputProvider.microphoneOnly.rawValue)
                Text("微信输入法 · 需要虚拟麦克风").tag(VoiceInputProvider.externalIME.rawValue)
                Text("macOS 本机中文识别 · 无需虚拟麦克风").tag(VoiceInputProvider.systemSpeech.rawValue)
            }.pickerStyle(.radioGroup).labelsHidden()
        case .permissions:
            PermissionRows(model: model)
            Text("列表里没有应用时，可从浮动引导卡拖入。已有应用时直接打开开关。返回后会自动检查，若系统要求重新打开应用，请按提示操作。")
            Button("重新检测") { model.refreshPermissions() }
        case .remote:
            RemoteConnection(model: model, guided: true)
        case .mic:
            Text("遥控器的语音会送到虚拟麦克风，再由输入法或录音软件接收。")
            MicReadiness(model: model, guided: true)
            if model.inputProvider == .microphoneOnly {
                Text("在通话或录音软件的麦克风列表中选择当前就绪的设备。不会更改系统默认输入。")
            }
        case .voice:
            if model.inputProvider == .externalIME {
                WeChatGuide()
                Text(model.weTypeEnabled ? "微信输入法已启用" : "使用 Fn 时，请安装微信输入法并在系统键盘设置中添加。")
                HStack {
                    Link("下载微信输入法", destination: URL(string: "https://z.weixin.qq.com/")!)
                    Link("键盘设置", destination: URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                }
                Button("语音快捷键：\(model.externalShortcut.title)") { editingShortcut = true }
                Toggle("松开时再次发送（开关式快捷键）", isOn: $model.externalShortcutToggles)
                Text(model.externalShortcutToggles ? "在微信中选择按一下开始、再按一下结束。" : "在微信中设置按住说话，松开结束。")
                Label("微信输入法设置 → 语音输入 → 麦克风 → 自动检测", systemImage: "mic.fill")
                Text("说话时会临时切换默认麦克风。")
                if !model.micReady { Button("返回检查虚拟麦克风") { step = .mic } }
            } else {
                Text("首次开启时请允许语音识别，并确保系统已下载中文听写资源。")
            }
        case .finish: EmptyView()
        case .test:
            Text("首次启用接管可能需要管理员认证。语音期间会临时开启系统蓝牙诊断，仅处理目标遥控器音频。").font(.callout).foregroundStyle(.secondary)
            if steps.contains(.mic) && !model.micReady {
                Button("返回检查虚拟麦克风") { step = .mic }
            }
            VoiceTest(model: model) {
                audioBaseline = model.signalCount
                confirmed = false
            }
            Toggle("已确认输入文字或录音效果正确", isOn: $confirmed)
                .disabled(model.signalCount <= audioBaseline || !model.inputEnabled)
        }
    }
}

struct RemoteConnection: View {
    @ObservedObject var model: AppModel
    let guided: Bool
    @State private var baseline = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(model.deviceSummary, systemImage: "av.remote.fill").font(.headline)
            HStack {
                Link("打开蓝牙设置", destination: URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
                Button("刷新连接") { model.inspectRemote() }
            }
            Text(model.hidStatus).foregroundStyle(.secondary)
            if !guided { Toggle("测试按键时暂停映射", isOn: $model.testingKeys) }
            if model.testingKeys {
                Text("按键测试中 · 映射与语音输入已暂停").foregroundStyle(.orange)
                Label(model.keyCount > baseline ? "收到按键 · \(model.lastKey)" : "请按方向键测试，测试时不会执行映射", systemImage: "keyboard")
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
            Text("普通模式优先直接连接。按键无效或输出原始字母时，可启用独占接管。未注册按需服务时需要管理员认证。")
            HStack {
                Button("启用独占按键适配") { model.startKeyboardAdaptation() }
                    .disabled(model.deviceVoiceActive || model.authorizing || !model.permissionsReady)
                if model.deviceVoiceActive || model.authorizing {
                    Button("停止接管") { model.stopDeviceVoice() }
                }
            }
            Text(model.deviceVoiceStatus).font(.callout).foregroundStyle(.secondary)
        }
        .onAppear {
            baseline = model.keyCount
            if guided { model.testingKeys = true }
            model.inspectRemote()
        }
        .onDisappear { model.testingKeys = false }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if guided { model.testingKeys = true }
            model.inspectRemote()
        }
    }
}

struct MicReadiness: View {
    @ObservedObject var model: AppModel
    var guided = false
    @State private var showingGuide = false
    @State private var confirming = false
    @State private var waiting = false
    @State private var openFailed = false

    private var busy: Bool {
        model.deviceAudioEnabled || model.stoppingAudio || model.authorizing || model.micPhase == .checking
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if model.micPhase == .checking { ProgressView().controlSize(.small) }
                else {
                    Image(systemName: model.micReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(model.micReady ? Color.green : Color.orange)
                }
                Text(model.micStatus).font(.headline)
                Spacer()
                Button("刷新检测") { model.refreshMic() }.disabled(busy)
            }
            if model.micReady {
                if model.usingBlackHole {
                    Text("当前使用 BlackHole 2ch 兼容模式，可继续设置。安装专用驱动后将优先使用 IPRC1000 Mic。")
                } else if let version = model.driverVersion {
                    Text("IPRC1000 Mic · 驱动 \(version) · 已验证音频回调").foregroundStyle(.secondary)
                } else {
                    Text("系统仍识别该设备，但未找到驱动版本。建议重新安装以便重启后继续使用。")
                }
            } else if model.micPhase != .checking {
                Text(model.micPhase == .missing
                     ? "微信语音和录音需要虚拟麦克风。仅按键和本机识别可以跳过安装。"
                     : "请先刷新检测。刚安装或修复过驱动时，可重启 Mac 后再试。")
            }
            if guided || model.micPhase != .checking {
                HStack {
                    if !model.micReady || model.usingBlackHole || model.driverVersion == nil {
                        Button(model.driverVersion == nil ? "安装虚拟麦克风…" : "修复虚拟麦克风…") {
                            confirming = true
                        }.buttonStyle(.borderedProminent).disabled(busy)
                    }
                    Button(showingGuide ? "收起安装说明" : "安装与使用说明") { showingGuide.toggle() }
                    if guided || showingGuide {
                        Link("声音设置", destination: URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
                    }
                }
            }
            if showingGuide {
                Text("① 结束通话和录音，打开内置驱动安装包，按系统提示授权。\n② 安装结束后返回这里，确认显示设备名称和采样率。\n③ 微信输入法选「自动检测」，录音或会议软件选上方显示的设备。按住遥控器麦克风试说，确认收到声音。")
                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                if model.micReady && !model.usingBlackHole && model.driverVersion != nil {
                    Button("重新安装驱动…") { confirming = true }.disabled(busy)
                }
            }
            if model.deviceAudioEnabled && (!model.micReady || showingGuide || model.usingBlackHole) {
                Button("停止语音以检查或安装") { model.stopDeviceAudio() }.disabled(model.stoppingAudio)
            }
            if waiting { Text("请在系统安装器中完成安装，返回后将重新检测。") }
            if openFailed {
                Text("无法打开内置安装包。请使用相同签名版本的完整安装包，勾选虚拟麦克风。")
                Link("查看发布页", destination: URL(string: "https://github.com/wangchll/IPRC1000/releases/latest")!)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .onAppear { if guided && model.micPhase != .checking { model.refreshMic() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if waiting || (guided && !model.micReady && model.micPhase != .checking) {
                waiting = false
                model.refreshMic()
            }
        }
        .alert("安装 IPRC1000 Mic？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("打开安装器") {
                guard !busy else { return }
                guard let url = Bundle.main.url(forResource: "IPRC1000-Mic", withExtension: "pkg"),
                      NSWorkspace.shared.open(url) else { openFailed = true; return }
                openFailed = false
                waiting = true
            }
        } message: {
            Text("仅安装或修复专用虚拟麦克风，保留现有 BlackHole。需要管理员授权，驱动变化时系统播放和录音会短暂中断。请先结束通话和录音。")
        }
    }
}

struct WeChatGuide: View {
    @State private var show = false
    @State private var page = 0
    private let steps = [("菜单", "menu"), ("语音设置", "settings"), ("麦克风", "microphone")]
    private let root = "https://raw.githubusercontent.com/zfdang/remote-buddy/e938d04bf4379b45c2a2b86847ab0c8e4c97d58f/Resources/Onboarding/"

    var body: some View {
        DisclosureGroup("查看微信输入法设置截图（从 GitHub 加载）", isExpanded: $show) {
            if show {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("步骤", selection: $page) {
                        ForEach(steps.indices, id: \.self) { i in Text(steps[i].0).tag(i) }
                    }.pickerStyle(.segmented).labelsHidden()
                    let url = URL(string: root + "weixin-input-" + steps[page].1 + "-light.jpg")!
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            Link(destination: url) { image.resizable().scaledToFit().frame(maxHeight: 280) }
                        case .failure: Link("图片加载失败，打开原图", destination: url)
                        default: ProgressView()
                        }
                    }.id(page)
                    Text("截图来自 Remote Buddy。请按本应用显示的快捷键配置，麦克风选自动检测。")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.top, 10)
            }
        }
    }
}
