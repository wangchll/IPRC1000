import SwiftUI
import ServiceManagement

@MainActor
final class SoftwareUpdate: ObservableObject {
    private struct Release: Decodable {
        let tag_name: String
        let assets: [Asset]
        struct Asset: Decodable { let name: String; let size: Int }
    }

    private let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private let package = "IPRC1000-GitHub-AdHoc.pkg"
    private let publicKey = Bundle.main.url(forResource: "Update", withExtension: "pub")
        .flatMap { try? Data(contentsOf: $0) }
    @Published private(set) var message = ""
    @Published private(set) var busy = false
    @Published private(set) var installer: URL?
    private var checked = false
    private var verifiedVersion = ""
    private var signature = Data()
    private var handedOff = false

    private func validInstaller() -> Bool {
        guard let installer, let publicKey, let bytes = try? Data(contentsOf: installer) else { return false }
        return UpdateSignature.verify(version: verifiedVersion, package: bytes,
                                      signature: signature, publicKey: publicKey)
    }

    func discard() {
        if let installer, !handedOff {
            try? FileManager.default.removeItem(at: installer.deletingLastPathComponent())
        }
        installer = nil
    }

    func install() {
        guard !busy, let installer else { return }
        guard validInstaller() else {
            discard()
            message = "缓存已变化，已拒绝安装，请重新检查更新。"
            return
        }
        if Bundle.main.url(forResource: "SigningVariant", withExtension: nil).flatMap({ try? String(contentsOf: $0, encoding: .utf8) })?.contains("Local") == true,
           [CaptureRegistration.service, SMAppService.mainApp].contains(where: {
               $0.status == .enabled || $0.status == .requiresApproval
           }) {
            message = "请先到通用设置选择“准备卸载或更换签名版本”，然后再安装发布版。"
            return
        }
        handedOff = NSWorkspace.shared.open(installer)
        if handedOff { NSApp.terminate(nil) }
        else { message = "无法打开系统安装器。" }
    }

    func check(automatic: Bool = false) async {
        guard !busy, !automatic || !checked else { return }
        checked = true
        busy = true
        defer { busy = false }
        message = "正在检查更新…"
        do {
            let endpoint = URL(string: "https://api.github.com/repos/wangchll/IPRC1000/releases/latest")!
            let (data, response) = try await URLSession.shared.data(from: endpoint)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let release = try JSONDecoder().decode(Release.self, from: data)
            guard let version = UpdateSignature.newerVersion(release.tag_name, than: current) else {
                discard()
                message = "当前版本 \(current)，暂无更高的正式版本。"
                return
            }
            guard let publicKey, let asset = release.assets.first(where: { $0.name == package }),
                  (1...100_000_000).contains(asset.size),
                  release.assets.contains(where: { $0.name == package + ".sig" && $0.size == 64 }) else {
                discard()
                message = "发现 \(version)，缺少更新公钥或签名。请在发布页核对。"
                return
            }
            if version == verifiedVersion && validInstaller() {
                message = "\(version) 已下载，重新验签通过。"
                return
            }
            discard()
            message = "正在下载并验证 \(version)…"
            let base = URL(string: "https://github.com/wangchll/IPRC1000/releases/download/")!
                .appendingPathComponent(release.tag_name)
            let signature = try await download(base.appendingPathComponent(package + ".sig"), size: 64)
            let bytes = try await download(base.appendingPathComponent(package), size: asset.size)
            guard UpdateSignature.verify(version: version, package: bytes, signature: signature, publicKey: publicKey) else {
                message = "签名不匹配，已拒绝更新。"
                return
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
            let file = folder.appendingPathComponent(package)
            do { try bytes.write(to: file, options: .withoutOverwriting) }
            catch { try? FileManager.default.removeItem(at: folder); throw error }
            verifiedVersion = version
            self.signature = signature
            installer = file
            message = "\(version) 发布版已验签。安装前请停止接管并退出应用。"
        } catch { message = "更新未完成。\(error.localizedDescription)" }
    }

    private func download(_ url: URL, size: Int) async throws -> Data {
        let (file, response) = try await URLSession.shared.download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.url?.scheme == "https",
              try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == size else {
            throw URLError(.badServerResponse)
        }
        return try Data(contentsOf: file)
    }
}

struct ReleaseCheck: View {
    @ObservedObject var update: SoftwareUpdate
    @AppStorage("checkReleaseOnLaunch") private var automatic = false
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("版本 " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                Toggle("启动时检查并下载签名更新", isOn: $automatic)
                Spacer()
                Button("检查更新") { Task { await update.check() } }.disabled(update.busy)
                Link("发布页", destination: URL(string: "https://github.com/wangchll/IPRC1000/releases/latest")!)
            }
            if !update.message.isEmpty { Text(update.message).font(.caption) }
            if update.installer != nil {
                HStack {
                    Button("打开安装器") { confirm = true }
                    Button("清除下载") { update.discard() }
                }.disabled(update.busy)
            }
        }
        .task { if automatic { await update.check(automatic: true) } }
        .alert("安装 GitHub 发布版？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("打开安装器并退出") {
                update.install()
            }
        } message: {
            Text("将停止接管并退出应用。发布版采用临时签名，覆盖本地签名版后可能需要重新授权。")
        }
    }
}
