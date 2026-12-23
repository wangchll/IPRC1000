import SwiftUI
import CRemoteSupport
import ServiceManagement

@MainActor
enum CaptureRegistration {
    static let service = SMAppService.daemon(plistName: "local.iprc1000.capture.plist")
}

struct GeneralSettings: View {
    @ObservedObject var model: AppModel
    @State private var status = CaptureRegistration.service.status
    @State private var login = SMAppService.mainApp.status
    @State private var error = ""
    @State private var probing = false
    @State private var report = ""
    @State private var preparing = false
    @State private var uninstalling = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Button("重新运行设置向导") { model.showSetup = true }
            PermissionRows(model: model)
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    Label("按需接管服务", systemImage: "lock.shield").font(.headline)
                    Text("默认按次认证。注册后需要管理员在系统设置中批准。检查服务只验证身份和通信，不启动采集。停止接管后进程退出。")
                    HStack {
                        Text(status == .enabled ? "已批准" : status == .requiresApproval ? "等待系统批准" : "使用临时认证")
                        Spacer()
                        Button(status == .enabled || status == .requiresApproval ? "取消注册" : "注册按需服务") {
                            change(CaptureRegistration.service, status)
                        }.disabled(model.deviceVoiceActive || model.authorizing || probing)
                    }
                    if status == .enabled {
                        Button("检查服务连接") {
                            probing = true
                            Task {
                                let code = await Task.detached { iprc_service_probe() }.value
                                report = code == 0 ? "服务身份和通信正常，尚未测试设备采集。" : CaptureFailure.message(code)
                                probing = false
                            }
                        }.disabled(probing || model.deviceVoiceActive || model.authorizing)
                    }
                    if !report.isEmpty { Text(report).font(.callout) }
                    Divider()
                    Toggle("登录时启动", isOn: Binding(get: {
                        login == .enabled || login == .requiresApproval
                    }, set: { _ in change(SMAppService.mainApp, login) }))
                    if status == .requiresApproval || login == .requiresApproval {
                        Button("打开登录项与扩展") { SMAppService.openSystemSettingsLoginItems() }
                    }
                    if !error.isEmpty { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
                }.padding(10)
            }
            HStack {
                Button("准备更换签名版本") { preparing = true }
                    .alert("停止接管并清理注册？", isPresented: $preparing) {
                        Button("取消", role: .cancel) {}
                        Button("继续") { prepare(uninstall: false) }
                    } message: { Text("这会关闭登录启动并取消按需服务注册，保留映射与个人设置。") }
                Spacer()
                Button("卸载 IPRC1000…", role: .destructive) { uninstalling = true }
                    .alert("卸载 IPRC1000？", isPresented: $uninstalling) {
                        Button("取消", role: .cancel) {}
                        Button("继续卸载", role: .destructive) { prepare(uninstall: true) }
                    } message: {
                        Text("请先结束通话和录音。继续后将停止接管、关闭登录启动、取消按需服务注册并退出应用。在系统安装器中点击「安装」并授权后，将移除应用和 IPRC1000 Mic，音频可能短暂中断。保留按键配置和已有的 BlackHole。若在安装器中取消，需手动重新启用服务和登录启动。")
                    }
            }.disabled(model.authorizing || probing)
            Text("切换签名版本后，请重新检查输入监控、辅助功能及按需服务。")
                .font(.caption).foregroundStyle(.secondary)
            ReleaseCheck(update: model.update)
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func prepare(uninstall: Bool) {
        error = ""
        report = ""
        var package: URL?
        defer { refresh() }
        do {
            if uninstall {
                guard Bundle.main.bundlePath == "/Applications/IPRC1000 Adapter.app",
                      let source = Bundle.main.url(forResource: "IPRC1000-Uninstaller", withExtension: "pkg") else {
                    error = "请从应用程序目录打开完整安装版，或使用发布页的独立卸载包。"
                    return
                }
                // Installer needs the package to remain accessible after deleting the app.
                let copy = FileManager.default.temporaryDirectory
                    .appendingPathComponent("IPRC1000-Uninstaller-\(UUID().uuidString).pkg")
                try FileManager.default.copyItem(at: source, to: copy)
                package = copy
            }
            model.stopDeviceVoice()
            for service in [CaptureRegistration.service, SMAppService.mainApp]
            where service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
            guard let package else {
                report = "已清理注册，请退出应用后运行新版安装包。"
                return
            }
            guard NSWorkspace.shared.open(package) else {
                try? FileManager.default.removeItem(at: package)
                error = "无法打开系统安装器。已停止接管并清理注册，请使用独立卸载包。"
                return
            }
            NSApp.terminate(nil)
        } catch {
            if let package { try? FileManager.default.removeItem(at: package) }
            self.error = error.localizedDescription
        }
    }

    private func refresh() {
        status = CaptureRegistration.service.status
        login = SMAppService.mainApp.status
    }

    private func change(_ service: SMAppService, _ current: SMAppService.Status) {
        error = ""
        report = ""
        do {
            if current == .enabled || current == .requiresApproval { try service.unregister() }
            else {
                guard Bundle.main.bundlePath == "/Applications/IPRC1000 Adapter.app" else {
                    error = "请先用安装包安装，再从应用程序目录打开。"
                    return
                }
                try service.register()
            }
        } catch { self.error = error.localizedDescription }
        refresh()
    }
}
