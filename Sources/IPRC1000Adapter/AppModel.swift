import AppKit
import CoreBluetooth
import CoreAudio
import IOBluetooth
import Speech
import ApplicationServices
import Foundation
import IOKit.hid

@MainActor
final class AppModel: ObservableObject {
    let mappings = MappingStore()
    let update = SoftwareUpdate()
    let permissionGuide = PermissionGuide()

    @Published var showSetup = !UserDefaults.standard.bool(forKey: "setupCompleted")
    @Published var listeningAllowed = false
    @Published var accessibilityAllowed = false
    @Published var bluetoothAccess = CBManager.authorization
    @Published var speechAccess = SFSpeechRecognizer.authorizationStatus()
    @Published var micStatus = "尚未检测"
    @Published var weTypeEnabled = false
    @Published var keyCount = 0
    @Published var testingKeys = false {
        didSet {
            guard oldValue != testingKeys else { return }
            if testingKeys {
                cancelGestures()
                stopVoiceInput(preservingRequest: true)
            } else if deviceAudioEnabled && inputRequested { enableTranscription() }
        }
    }
    @Published var deviceSummary = "尚未检查配对"
    enum MicPhase { case checking, missing, failed, ready }
    @Published private(set) var micPhase: MicPhase = .checking
    var micReady: Bool { micPhase == .ready }
    var usingBlackHole: Bool { voice.outputRoute?.uid == "BlackHole2ch_UID" }
    private var micCheck: Task<Void, Never>?
    @Published var driverVersion: String?
    @Published var authorizing = false
    @Published var audioCount = 0
    @Published var signalCount = 0
    @Published var stoppingAudio = false
    @Published var gain = UserDefaults.standard.object(forKey: "micGain") as? Double ?? 1 {
        didSet {
            voice.gain = gain
            UserDefaults.standard.set(gain, forKey: "micGain")
        }
    }
    var permissionsReady: Bool { listeningAllowed && accessibilityAllowed }

    @Published var hidStatus = "正在启动按键适配…"
    @Published var hidReady = false
    @Published var voiceStatus = "正在启动语音适配…"
    @Published var voiceReady = false
    @Published var voiceLevel: Float = 0
    @Published var voiceInputDiagnostics = "尚未收到设备报告"
    @Published var deviceVoiceStatus = "临时 HCI 音频未启动；按键仅接管目标遥控器"
    @Published var deviceVoiceActive = false
    @Published var deviceAudioAvailable = false
    @Published var deviceAudioEnabled = false
    @Published var transcript = ""
    @Published var transcriptionStatus = "转写未启动"
    @Published var cursorInputStatus = "启用后，请点入目标输入框，按住遥控器麦克风说话，松开后自动输入"
    @Published var inputEnabled = false
    @Published var inputRequested = false
    @Published var inputProvider = VoiceInputProvider(rawValue: UserDefaults.standard.string(forKey: "voiceInputProvider") ?? "") ?? .systemSpeech {
        didSet {
            if inputProvider != oldValue { reconfigureInput() }
            UserDefaults.standard.set(inputProvider.rawValue, forKey: "voiceInputProvider")
        }
    }
    @Published var externalShortcut: KeyBinding = {
        guard let data = UserDefaults.standard.data(forKey: "externalVoiceShortcut"),
              let binding = try? JSONDecoder().decode(KeyBinding.self, from: data) else {
            return .modifierOnly([.function])
        }
        return binding
    }() {
        didSet {
            if inputProvider == .externalIME && oldValue != externalShortcut { reconfigureInput() }
            if let data = try? JSONEncoder().encode(externalShortcut) {
                UserDefaults.standard.set(data, forKey: "externalVoiceShortcut")
            }
        }
    }
    @Published var externalShortcutToggles = UserDefaults.standard.bool(forKey: "externalVoiceShortcutToggles") {
        didSet {
            if inputProvider == .externalIME && oldValue != externalShortcutToggles { reconfigureInput() }
            UserDefaults.standard.set(externalShortcutToggles, forKey: "externalVoiceShortcutToggles")
        }
    }
    @Published var lastKey = "—"
    @Published var lastRemoteKey: RemoteKey?

    private let hid = HIDController()
    private let voice = VoiceController()
    private let deviceVoice = HCIVoiceInput()
    private let transcription = VoiceTranscription()
    private let cursorInput = CursorTextInput()
    private let externalVoice = ExternalVoiceInput()
    private var voiceFilterTimer: Timer?
    private var started = false
    private var hidStarted = false
    private struct Press {
        let pid: pid_t?
        let profile: UUID
        let single: KeyBinding
        var timer: Task<Void, Never>?
        var waitingForSecond = false
        var fired = false
    }
    private var presses: [RemoteKey: Press] = [:]

    private func fire(_ key: RemoteKey, _ action: KeyBinding) {
        guard let press = presses[key] else { return }
        presses[key]?.fired = true
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == press.pid else { return }
        KeyEmitter.emit(action)
        KeyEmitter.release(action)
    }

    private func press(_ key: RemoteKey) {
        let app = NSWorkspace.shared.frontmostApplication
        guard let profile = mappings.profile(for: app?.bundleIdentifier) else { return }
        let single = profile.values[key] ?? .none
        let old = presses.removeValue(forKey: key)
        old?.timer?.cancel()
        if key == .microphone || (profile.doubleTap[key] == nil && profile.longPress[key] == nil) {
            heldBindings[key] = (single, app?.processIdentifier)
            KeyEmitter.emit(single)
            return
        }
        presses[key] = Press(pid: app?.processIdentifier, profile: profile.id, single: single)
        if let old, old.waitingForSecond, old.profile == profile.id,
           old.pid == app?.processIdentifier, let double = profile.doubleTap[key] {
            fire(key, double)
        } else if let long = profile.longPress[key] {
            presses[key]?.timer = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(550))
                if !Task.isCancelled { self?.fire(key, long) }
            }
        }
    }

    private func releaseGesture(_ key: RemoteKey) -> Bool {
        guard let press = presses[key] else { return false }
        press.timer?.cancel()
        if press.fired {
            presses[key] = nil
        } else if mappings.profiles.first(where: { $0.id == press.profile })?.doubleTap[key] != nil {
            presses[key]?.waitingForSecond = true
            presses[key]?.timer = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                self?.fire(key, press.single)
                self?.presses[key] = nil
            }
        } else {
            fire(key, press.single)
            presses[key] = nil
        }
        return true
    }

    func cancelGestures() {
        for press in presses.values { press.timer?.cancel() }
        presses.removeAll()
        for binding in heldBindings.values { KeyEmitter.release(binding.action) }
        heldBindings.removeAll()
    }

    private var heldBindings: [RemoteKey: (action: KeyBinding, pid: pid_t?)] = [:]

    func start() {
        guard !started else { return }
        started = true

        hid.onStatus = { [weak self] message, ready in
            MainActor.assumeIsolated {
                guard let self else { return }
                let lostMapping = self.hidReady && !ready
                self.hidStatus = message
                self.hidReady = ready
                if lostMapping && self.inputEnabled {
                    self.stopVoiceInput(preservingRequest: true)
                    self.cursorInputStatus = "遥控器按键通道已失效，已停止语音并恢复现场"
                }
            }
        }
        hid.onReset = { [weak self] in MainActor.assumeIsolated { self?.cancelGestures() } }
        hid.onKey = { [weak self] key in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.keyCount += 1
                self.lastKey = key.title
                self.lastRemoteKey = key
                if self.testingKeys || (self.stoppingAudio && key == .microphone) { return }
                if key == .microphone, self.inputEnabled {
                    if self.inputProvider == .externalIME {
                        let wasActive = self.externalVoice.active
                        self.cursorInputStatus = self.externalVoice.begin(shortcut: self.externalShortcut, toggle: self.externalShortcutToggles)
                        if !wasActive && self.externalVoice.active {
                            if self.externalVoice.usingHelper { self.voice.directBlackHoleOutput = false }
                            else { self.voice.prepareExternalAudio() }
                        }
                    }
                    return
                }
                if key == .unknown16 {
                    if let profileName = self.mappings.selectNextProfile() {
                        self.lastKey = "已切换：\(profileName)"
                    }
                    return
                }
                self.press(key)
            }
        }
        hid.onKeyRepeat = { [weak self] key in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard key != .unknown16 else { return }
                if key == .microphone, self.inputEnabled { return }
                if self.testingKeys { return }
                guard let held = self.heldBindings[key] else { return }
                guard let pid = held.pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                    self.cancelGestures()
                    return
                }
                KeyEmitter.emitRepeat(held.action)
            }
        }
        hid.onKeyUp = { [weak self] key in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard key != .unknown16 else { return }
                if let held = self.heldBindings.removeValue(forKey: key) {
                    KeyEmitter.release(held.action)
                    return
                }
                if key == .microphone, self.inputEnabled {
                    // Finish external input only after the actual PCM queue has drained.
                    if self.inputProvider == .externalIME { self.externalVoice.remoteReleased() }
                    return
                }
                _ = self.releaseGesture(key)
            }
        }
        voice.onStatus = { [weak self] message, ready in
            Task { @MainActor in
                self?.voiceStatus = message
                self?.voiceReady = ready
            }
        }
        voice.onLevel = { [weak self] level in
            Task { @MainActor in self?.voiceLevel = level }
        }

        hid.onInputDiagnostics = { [weak self] message in
            MainActor.assumeIsolated { self?.voiceInputDiagnostics = message }
        }
        hid.onVoiceReport = { [weak self] report, reportID in
            // IOHID is scheduled on the main runloop; preserve report/lifecycle ordering.
            MainActor.assumeIsolated {
                guard let self, !self.deviceVoiceActive else { return }
                self.voice.receive(report, reportID: reportID)
            }
        }
        hid.onVoiceConnection = { [weak self] ready in
            MainActor.assumeIsolated {
                guard let self, !self.deviceVoiceActive else { return }
                self.voice.connectionChanged(ready)
            }
        }
        deviceVoice.onIsolation = { [weak self] ready in
            guard let self else { return }
            self.hid.exclusiveConnectionChanged(ready)
            if ready && self.inputRequested { self.enableTranscription() }
            if !ready {
                self.stopVoiceInput(preservingRequest: true)
                if self.inputRequested { self.cursorInputStatus = "已启用，等待目标遥控器重新连接" }
            }
        }
        deviceVoice.onKeyboard = { [weak self] report in
            self?.hid.receiveExclusiveKeyboard(report)
        }
        deviceVoice.onInputDiagnostics = { [weak self] message in
            self?.voiceInputDiagnostics = message
        }
        deviceVoice.onStatus = { [weak self] message, active in
            let wasActive = self?.deviceVoiceActive == true
            self?.deviceVoiceStatus = message
            self?.deviceVoiceActive = active
            self?.authorizing = !active && self?.deviceVoice.isRunning == true
            if !active { self?.voice.connectionChanged(false) }
            if !active, let self, !self.deviceVoice.isRunning {
                if wasActive || self.inputRequested { self.stopVoiceInput() }
                if !self.hidStarted && self.permissionsReady && !self.shuttingDown { self.hidStarted = true; self.hid.start() }
            }
        }
        deviceVoice.onAudioAvailable = { [weak self] available in
            guard let self else { return }
            self.deviceAudioAvailable = available
            if !available {
                self.voice.connectionChanged(false)
            }
        }
        deviceVoice.onStopping = { [weak self] value in self?.stoppingAudio = value }
        deviceVoice.onAudioMode = { [weak self] enabled in
            guard let self else { return }
            self.deviceAudioEnabled = enabled
            if !enabled {
                self.stopVoiceInput(preservingRequest: true)
                self.voice.connectionChanged(false)
            } else if self.inputRequested { self.enableTranscription() }
        }
        deviceVoice.onReport = { [weak self] report, changed in
            guard let self else { return }
            guard !self.testingKeys else { return }
            if changed { self.voice.connectionChanged(true) }
            self.voice.receive(report, reportID: 0xF7)
        }
        externalVoice.onBeforeFn = { [weak self] in self?.hid.prepareDeviceFilter() == true }
        externalVoice.onStatus = { [weak self] message in self?.cursorInputStatus = message }
        transcription.onText = { [weak self] text in self?.transcript = text }
        transcription.onStatus = { [weak self] text in
            self?.transcriptionStatus = text
            self?.speechAccess = SFSpeechRecognizer.authorizationStatus()
        }
        transcription.onEnabled = { [weak self] enabled in self?.inputEnabled = enabled }
        transcription.onBegin = { [weak self] in
            let target = CursorTextInput()
            target.onStatus = { [weak self] message in self?.cursorInputStatus = message }
            target.begin()
            return { [weak self] text in
                self?.cursorInputStatus = target.insert(text)
            }
        }
        cursorInput.onStatus = { [weak self] message in self?.cursorInputStatus = message }
        voice.onSamples = { [weak self] samples in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.audioCount += 1
                guard self.inputEnabled else { return }
                if self.inputProvider == .systemSpeech { self.transcription.append(samples) }
                else if self.inputProvider == .externalIME && self.externalVoice.active { self.externalVoice.append(samples) }
                if samples.contains(where: { abs(Int($0)) >= 128 }) { self.signalCount += 1 }
            }
        }
        voice.onUtteranceEnd = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.inputProvider == .systemSpeech { self.transcription.finish() }
                else { self.externalVoice.finish() }
            }
        }
        gain = gain.isFinite ? min(3, max(0.5, gain)) : 1
        voice.gain = gain
        voice.start()
        healthTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.micReady, !self.stoppingAudio, !self.voice.outputHealthy else { return }
                self.audioDevicesChanged()
            }
        }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.audioDevicesChanged() }
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                               &devicesProperty, .main, listener) == noErr {
            devicesListener = listener
        }
        refreshPermissions()
        refreshMic()
    }

    private var resumeAudio = false
    private var resumeInput = false
    private var devicesProperty = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var healthTimer: Timer?
    private var devicesListener: AudioObjectPropertyListenerBlock?

    func prepareForSleep() {
        cancelGestures()
        resumeAudio = deviceAudioEnabled
        resumeInput = inputRequested
        if resumeAudio { stopDeviceAudio() }
    }

    func resumeAfterSleep() {
        refreshPermissions()
        refreshMic()
        defer { resumeAudio = false; resumeInput = false }
        guard resumeAudio && deviceVoiceActive && permissionsReady,
              inputProvider == .systemSpeech || voice.outputReady else { return }
        inputRequested = resumeInput
        deviceVoice.startAudio()
    }

    private func audioDevicesChanged() {
        let next = BlackHoleOutput.preferredDevice()?.id
        guard !shuttingDown, !stoppingAudio, next != voice.outputRoute?.id || (next != nil && micPhase != .checking && !voice.outputHealthy) else { return }
        if deviceAudioEnabled && inputProvider != .systemSpeech {
            let resume = inputRequested
            stopVoiceInput()
            refreshOutput()
            if voice.outputReady && resume { enableTranscription() }
            else if !voice.outputReady {
                stopDeviceAudio()
                deviceVoiceStatus = "虚拟麦克风断开，已停止语音。连接后请重新开启。"
            }
        } else { refreshOutput() }
    }

    private var shuttingDown = false

    func shutdown() {
        permissionGuide.close()
        shuttingDown = true
        update.discard()
        micCheck?.cancel()
        healthTimer?.invalidate()
        if let devicesListener {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                   &devicesProperty, .main, devicesListener)
            self.devicesListener = nil
        }
        cancelGestures()
        deviceVoice.stop()
        stopVoiceInput()
        hid.stop()
    }

    private func prepareCapture() {
        guard !deviceVoice.isRunning else { return }
        hid.stop()
        hidStarted = false
        hidReady = false
    }

    func startDeviceVoice() {
        guard !authorizing, !stoppingAudio, !testingKeys else { return }
        guard permissionsReady else { showSetup = true; return }
        if !deviceAudioEnabled && inputProvider != .systemSpeech && !voice.outputHealthy { refreshMic() }
        if inputProvider != .systemSpeech && !voice.outputReady {
            cursorInputStatus = micStatus
            deviceVoiceStatus = "请先安装或修复虚拟麦克风"
            return
        }
        inputRequested = true
        cursorInputStatus = "正在启用蓝牙语音输入，等待目标遥控器接管"
        prepareCapture()
        deviceVoice.start(audio: true)
    }
    func startScopedDeviceVoice() {
        prepareCapture()
        deviceVoice.startScopedAudio()
    }
    func startKeyboardAdaptation() {
        guard !authorizing, !stoppingAudio else { return }
        guard permissionsReady else { showSetup = true; return }
        prepareCapture()
        deviceVoice.start(audio: false)
    }
    func stopDeviceAudio() {
        stopVoiceInput()
        deviceVoice.stopAudio()
    }
    func retryDeviceAudio() { deviceVoice.retryAudio() }
    func stopDeviceVoice() {
        resumeAudio = false
        deviceVoice.stop()
        stopVoiceInput()
    }
    private func reconfigureInput() {
        let resume = inputRequested
        stopVoiceInput(preservingRequest: resume)
        guard resume, deviceAudioEnabled, !stoppingAudio else { return }
        if inputProvider != .systemSpeech { refreshOutput() }
        enableTranscription()
    }

    func enableTranscription() {
        guard !testingKeys && !stoppingAudio else { return }
        guard deviceVoiceActive, deviceAudioEnabled else {
            cursorInputStatus = "请先启用蓝牙语音输入"
            return
        }
        inputRequested = true
        guard hid.prepareDeviceFilter() else {
            cursorInputStatus = "已启用，等待目标遥控器独占接管后开始输入"
            return
        }
        guard !inputEnabled else { return }
        if inputProvider == .systemSpeech {
            voice.directBlackHoleOutput = false
            transcription.enable()
        } else if !voice.outputReady {
            inputRequested = false
            cursorInputStatus = micStatus
        } else if inputProvider == .microphoneOnly {
            voice.directBlackHoleOutput = true
            inputEnabled = true
            cursorInputStatus = "请在录音或通话软件中选择虚拟麦克风。系统默认麦克风保持不变。"
        } else {
            guard externalShortcut.kind == .keyboard else {
                cursorInputStatus = "请配置外部输入法的语音快捷键"
                return
            }
            inputEnabled = true
            guard hid.maintainDeviceFilter() else {
                inputEnabled = false
                cursorInputStatus = "遥控器设备定向屏蔽未就绪，语音输入未启用"
                return
            }
            voiceFilterTimer?.invalidate()
            voiceFilterTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if !self.hid.maintainDeviceFilter() {
                        self.stopVoiceInput(preservingRequest: true)
                        self.cursorInputStatus = "设备定向屏蔽失效，已停用语音并恢复现场"
                    }
                }
            }
            transcriptionStatus = "由外部输入法完成识别与光标输入"
            cursorInputStatus = "已启用；按住遥控器说话时临时使用虚拟麦克风，结束后恢复系统麦克风"
        }
    }

    func stopVoiceInput(preservingRequest: Bool = false) {
        if !preservingRequest { inputRequested = false }
        voiceFilterTimer?.invalidate()
        voiceFilterTimer = nil
        inputEnabled = false
        transcription.disable()
        externalVoice.stop()
        voice.cancelExternalAudio()
        voice.directBlackHoleOutput = false
        cursorInputStatus = "语音输入已停用"
    }

    func testCursorInput() {
        guard let page = Bundle.main.url(forResource: "VoiceInputTest", withExtension: "html") else {
            cursorInputStatus = "缺少输入测试页"
            return
        }
        guard let browser = NSWorkspace.shared.urlForApplication(toOpen: page) else {
            cursorInputStatus = "未找到可打开测试页的浏览器"
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        cursorInputStatus = "正在打开独立浏览器测试页…"
        NSWorkspace.shared.open([page], withApplicationAt: browser, configuration: configuration) { [weak self] browserApp, error in
            let message = error?.localizedDescription
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard let self else { return }
                if let message { self.cursorInputStatus = "无法打开测试页：\(message)"; return }
                browserApp?.activate()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == browserApp?.processIdentifier else {
                        self.cursorInputStatus = "浏览器未处于前台，请点击测试输入框"
                        return
                    }
                    self.cursorInput.begin()
                    self.cursorInputStatus = self.cursorInput.insert("光标输入测试成功")
                }
            }
        }
    }

    func inspectRemote() {
        bluetoothAccess = CBManager.authorization
        guard bluetoothAccess != .denied && bluetoothAccess != .restricted else {
            deviceSummary = "系统未允许蓝牙访问"
            return
        }
        let matches = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [])
            .filter { $0.name == TargetRemote.productName }
        switch matches.count {
        case 0: deviceSummary = "尚未配对 IPRC1000"
        case 1: deviceSummary = matches[0].isConnected() ? "蓝牙已连接" : "已配对，请按任意键唤醒"
        default: deviceSummary = "检测到多只 IPRC1000，请仅保留一只配对"
        }
    }

    func refreshMic() {
        guard !deviceAudioEnabled, !shuttingDown else { return }
        refreshOutput()
    }

    private func refreshOutput(retry: Bool = true) {
        micCheck?.cancel()
        let driver = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL/IPRC1000Mic.driver")
        let installed = FileManager.default.fileExists(atPath: driver.path)
        driverVersion = (try? Data(contentsOf: driver.appendingPathComponent("Contents/Info.plist"))).flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
        }?["CFBundleShortVersionString"] as? String
        micPhase = .checking
        micStatus = "正在检查虚拟麦克风…"
        let result = voice.refreshOutput()
        // AudioDeviceStart can succeed before Core Audio has delivered a single buffer.
        micCheck = Task { [weak self] in
            for _ in 0..<5 {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self else { return }
                if self.voice.outputHealthy {
                    self.micStatus = "\(result) · \(self.voice.outputRate) Hz"
                    self.micPhase = .ready
                    return
                }
                if !self.voice.outputReady { break }
            }
            guard let self, !Task.isCancelled else { return }
            if retry && !self.deviceAudioEnabled && !self.shuttingDown {
                self.refreshOutput(retry: false)
                return
            }
            self.micPhase = installed || self.voice.outputRoute != nil ? .failed : .missing
            if self.voice.outputReady {
                self.micStatus = "虚拟麦克风未收到有效音频回调"
                if self.deviceAudioEnabled && self.inputProvider != .systemSpeech { self.stopDeviceAudio() }
            } else if installed && self.voice.outputRoute == nil {
                self.micStatus = "驱动已安装，系统尚未识别 IPRC1000 Mic"
            } else {
                self.micStatus = result
            }
        }
    }

    func refreshPermissions() {
        listeningAllowed = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        accessibilityAllowed = AXIsProcessTrusted()
        bluetoothAccess = CBManager.authorization
        speechAccess = SFSpeechRecognizer.authorizationStatus()
        weTypeEnabled = ExternalVoiceInput.weTypeEnabled
        if !permissionsReady {
            if deviceVoice.isRunning { stopDeviceVoice() }
            if hidStarted { hid.stop() }
            hidStarted = false
            hidReady = false
            hidStatus = listeningAllowed ? "需要辅助功能权限" : "需要输入监控权限"
        } else if !hidStarted && !deviceVoice.isRunning {
            hidStarted = true
            hid.start()
        }
    }

    func requestMonitoring() {
        if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeUnknown &&
           !UserDefaults.standard.bool(forKey: "inputMonitoringPromptRequested") {
            UserDefaults.standard.set(true, forKey: "inputMonitoringPromptRequested")
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        } else { openPermissionPane(.monitoring); return }
        permissionGuide.show(.monitoring, model: self)
        refreshPermissions()
    }

    func requestAccessibility() {
        if !UserDefaults.standard.bool(forKey: "accessibilityPromptRequested") {
            UserDefaults.standard.set(true, forKey: "accessibilityPromptRequested")
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        } else { openPermissionPane(.accessibility); return }
        permissionGuide.show(.accessibility, model: self)
        refreshPermissions()
    }

    func openPermissionPane(_ permission: GuidedPermission) {
        refreshPermissions()
        guard !permission.granted else { permissionGuide.close(); return }
        openPrivacy(permission == .monitoring ? "ListenEvent" : "Accessibility")
        permissionGuide.show(permission, model: self)
    }

    func openPrivacy(_ pane: String) {
        permissionGuide.close()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}
