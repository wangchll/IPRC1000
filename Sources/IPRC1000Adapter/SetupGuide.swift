import SwiftUI
import CoreBluetooth
import Speech

struct PermissionRows: View {
    @ObservedObject var model: AppModel

    var body: some View {
        GroupBox {
            VStack(spacing: 12) {
                row("输入监控", "接收遥控器按键", model.listeningAllowed, model.requestMonitoring)
                Divider()
                row("辅助功能", "发送快捷键和保护唤醒按键", model.accessibilityAllowed, model.requestAccessibility)
                if model.bluetoothAccess == .denied || model.bluetoothAccess == .restricted {
                    Divider()
                    row("蓝牙", "允许访问蓝牙设备", false) { model.openPrivacy("Bluetooth") }
                }
            }.padding(8)
        }
    }

    private func row(_ name: String, _ reason: String, _ allowed: Bool, _ request: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: allowed ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(allowed ? .green : .orange)
            Text(name).bold()
            Text(reason).foregroundStyle(.secondary)
            Spacer()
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
    @State private var step = 0
    @State private var keysOnly = false
    @State private var keyBaseline = 0
    @State private var audioBaseline = 0
    @State private var confirmed = false
    private var steps: [String] {
        ["选择用途", "系统权限", "连接遥控器"] + (keysOnly ? [] : ["语音配置", "试说一句"]) + ["完成设置"]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(steps[step]).font(.title.bold())
                Spacer()
                Text("第 \(step + 1) 步，共 \(steps.count) 步").foregroundStyle(.secondary)
            }
            ProgressView(value: Double(step + 1), total: Double(steps.count))
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if step == steps.count - 1 {
                        Label("请确认使用效果", systemImage: "checklist").font(.headline)
                        Text(model.permissionsReady ? "输入监控和辅助功能已允许" : "仍有权限未开启")
                        Text(model.keyCount > keyBaseline ? "已收到遥控器按键" : "尚未收到测试按键")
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
            Divider()
            HStack {
                Button("稍后设置") { model.showSetup = false }
                Spacer()
                if step > 0 { Button("上一步") { step -= 1 } }
                Button(step == steps.count - 1 ? "完成" : "下一步") {
                    if step == steps.count - 1 {
                        UserDefaults.standard.set(true, forKey: "setupCompleted")
                        model.showSetup = false
                    } else {
                        if step == 1 { keyBaseline = model.keyCount }
                        if step == 2 && !keysOnly { model.refreshMic() }
                        if step == 3 { audioBaseline = model.signalCount; confirmed = false }
                        if step == 0 && keysOnly && model.deviceAudioEnabled { model.stopDeviceAudio() }
                        step += 1
                    }
                }.buttonStyle(.borderedProminent)
                .disabled((step == 1 && !model.permissionsReady)
                          || (step == 2 && model.keyCount <= keyBaseline)
                          || (step == 3 && !keysOnly && model.inputProvider != .systemSpeech && !model.micReady)
                          || (step == 4 && (!confirmed || !model.inputEnabled))
                          || (step == steps.count - 1 && (!model.permissionsReady || !model.hidReady ||
                              (!keysOnly && (!confirmed || !model.inputEnabled)))))
            }
        }
        .padding(28).frame(width: 640, height: 540)
        .onAppear { model.refreshPermissions() }
        .onChange(of: model.hidReady) { _, ready in
            if !ready { confirmed = false; audioBaseline = model.signalCount; keyBaseline = model.keyCount }
        }
        .onChange(of: model.inputProvider) { _, _ in confirmed = false; audioBaseline = model.signalCount }
        .onDisappear { model.testingKeys = false }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case 0:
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
        case 1:
            PermissionRows(model: model)
            Text("从系统设置返回后会自动检查。若系统要求退出并重新打开，请按系统提示操作。")
            Button("重新检测") { model.refreshPermissions() }
        case 2:
            RemoteConnection(model: model, guided: true)
        case 3:
            if model.inputProvider == .externalIME {
                MicReadiness(model: model)
                WeChatGuide()
                Text(model.weTypeEnabled ? "微信输入法已启用" : "请安装微信输入法，并在系统键盘设置中添加它。")
                HStack {
                    Link("下载微信输入法", destination: URL(string: "https://z.weixin.qq.com/")!)
                    Link("键盘设置", destination: URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                }
                Label("语音快捷键 · \(model.externalShortcut.title)", systemImage: "keyboard")
                Text(model.externalShortcutToggles ? "在微信中选择按一下开始、再按一下结束。" : "在微信中设置按住说话，松开结束。")
                Label("微信输入法设置 → 语音输入 → 麦克风 → 自动检测", systemImage: "mic.fill")
                Text("说话时会临时切换默认麦克风。驱动缺失时请安装完整 PKG。")
            } else if model.inputProvider == .microphoneOnly {
                MicReadiness(model: model)
                Text("在通话或录音软件里选择相应麦克风。不会模拟快捷键或更改系统默认输入。")
            } else {
                Text("首次开启时请允许语音识别，并确保系统已下载中文听写资源。")
            }
            Text("首次启用接管可能需要管理员认证。语音期间会临时开启系统蓝牙诊断，仅处理目标遥控器音频。")
        default:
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
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(model.micStatus, systemImage: model.micReady ? "checkmark.circle.fill" : "mic.slash")
                Spacer()
                Button("重新检测") { model.refreshMic() }.disabled(model.deviceAudioEnabled)
            }
            if let version = model.driverVersion {
                Text("IPRC1000 Mic 驱动版本 \(version)").font(.caption).foregroundStyle(.secondary)
            }
            if !model.micReady {
                Text("仅按键和本机识别无需驱动。安装或修复时，请退出应用，重新运行完整 PKG 并勾选虚拟麦克风。安装可能中断音频。")
                    .font(.callout)
                Link("查看安装包", destination: URL(string: "https://github.com/wangchll/IPRC1000/releases/latest")!)
            }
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
