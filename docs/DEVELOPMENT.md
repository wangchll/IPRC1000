# 源码构建与验证

## Release 构建

需要 Apple Command Line Tools、Swift 6 和与编译器匹配的 macOS SDK。脚本默认 SDK 15.4；本次发布使用已安装的 26.5。不要用不指定 SDK 的开发构建替代 Release 检查。

```sh
export IPRC1000_SDK_PATH=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
export SDKROOT="$IPRC1000_SDK_PATH"
export CLANG_MODULE_CACHE_PATH=/private/tmp/iprc1000-module-cache
export SWIFT_MODULECACHE_PATH=/private/tmp/iprc1000-module-cache
swift build --disable-sandbox -c release --sdk "$SDKROOT"
```

## 分别打包与签名

```sh
IPRC1000_PACKAGE_VARIANT=GitHub-AdHoc IPRC1000_CODE_SIGN_IDENTITY=- scripts/package-app.sh
IPRC1000_PACKAGE_VARIANT=Local IPRC1000_CODE_SIGN_IDENTITY="本机签名身份" scripts/package-app.sh
```

两个变体分别输出到 `dist/IPRC1000 Adapter GitHub-AdHoc.app` 和 `dist/IPRC1000 Adapter Local.app`。脚本会覆盖各自输出目录，不修改 `/Applications` 中的安装。每个变体都执行严格签名校验。发布只分发 ad-hoc 变体，本机证书包保留用于本地验证。

Intel 使用独立架构与静态库，不替换 arm64 的默认路径：

```sh
scripts/build-libsbc-intel.sh
IPRC1000_PACKAGE_VARIANT=GitHub-AdHoc IPRC1000_CODE_SIGN_IDENTITY=- scripts/package-app-intel.sh
IPRC1000_PACKAGE_VARIANT=Local IPRC1000_CODE_SIGN_IDENTITY="本机签名身份" scripts/package-app-intel.sh
```

架构构建必须串行，避免 SwiftPM 共用中间目录时互相覆盖。Intel 自测可在 Rosetta 下运行，但不等同 Intel 蓝牙真机验收。libsbc 来源及重新链接说明见 [NOTICE](../NOTICE.md)。

## 回归检查

应用包内的 `Contents/MacOS/IPRC1000Adapter --self-test` 不提权、不打开设备、不触发输入法。它覆盖目标隔离、报告解析、映射、序号、首音缓冲和识别提交顺序。

独立回归入口：

- [原生捕获过滤器与生命周期](../Tools/NativeBluetoothCaptureProbe/README.md)：ASan/UBSan，模拟授权与传输，不访问设备。
- [配置租约与跨进程恢复](../Tools/HCITraceLeaseSelfTest/README.md)：唯一测试偏好域、并发锁、EOF/超时/拥有者死亡恢复。
- [实时 PCM 管道](../Tools/PCMStreamWriterSelfTest/README.md)：真实管道背压、取消、超时、EPIPE 与并发结束。
- `Tools/CaptureStartupSelfTest/main.c`：模拟系统认证，验证目标参数及无外部工具启动。

`--replay-wechat` / `--replay-wechat-rapid` 会实际切换输入源、默认麦克风和 Fn，必须安排独立测试输入框；不能混入无人值守的常规自测。`--diagnose-exclusive` 与 Debug 构建的五分钟诊断按钮只用于开发定位，不是用户安装和日常使用的前置步骤；Release 界面不显示五分钟入口。

协议和当前路径见 [VOICE_PROTOCOL](VOICE_PROTOCOL.md)、[VOICE_IMPLEMENTATION](VOICE_IMPLEMENTATION.md)。日期命名的实验记录保留历史证据，其旧依赖与结论不代表当前发布行为。

## 0.7.9 通用 PKG

在 Apple Silicon 上执行以下命令，按本机环境指定 SDK 和代码签名身份。

```sh
IPRC1000_SDK_PATH=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
IPRC1000_CODE_SIGN_IDENTITY="本机证书指纹" scripts/package-installer.sh
```

脚本使用临时目录分别构建 arm64 和 x86_64 主程序及微信组件。应用、微信组件与虚拟麦克风均为通用二进制。输出在 dist/0.7.9，包含 GitHub-AdHoc 和 Local 两个通用包、Intel-GitHub-AdHoc 独立包、通用卸载包与 SHA256SUMS。Intel 独立包的主程序和微信组件只包含 x86_64，系统声卡驱动仍为通用架构。安装包内的代码按变体签名，外层 PKG 无 Installer 签名。每个变体先构建 mic.pkg，再将同一组件封装为应用内的 IPRC1000-Mic.pkg。打包自测会展开内置安装器并逐字节核对驱动。

驱动源码包取自 BlackHole 0.7.3 的 BlackHole 目录及 LICENSE、VERSION。构建参数见 scripts/build-mic.sh。Tools/MicrophoneSelfTest 直接加载驱动测试名称、UID 与双声道读写，无需安装。正式发布前还需验证以下场景。

- 在全新账户分别测试首次授权、拒绝、撤销后重开、管理员认证取消和恢复。
- 检查仅安装 App、完整安装、旧驱动共存、同版本覆盖、缺失后修复和卸载。观察音频服务是否仅在驱动发生变化时重启。
- 在 Intel 与 Apple Silicon 上实测休眠唤醒、普通按键、独占接管切换、连发、双击及长按。
- 验证微信首字、尾音、连续短句、输入法和默认麦克风恢复，以及本机识别、固定麦克风录音。

## 签名更新

Tools/SignUpdate 与客户端共用 UpdateSignature.swift。更新签名使用 CryptoKit Ed25519，消息包括应用及分发渠道、三段式版本号和安装包 SHA-256。代码签名与更新密钥彼此独立。以下生成密钥的操作只需由发布负责人在首次启用签名更新时执行一次。

```sh
export IPRC1000_SDK_PATH=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
export IPRC1000_UPDATE_KEY="$HOME/.iprc1000-release-key"
swiftc -sdk "$IPRC1000_SDK_PATH" -module-cache-path /private/tmp/iprc1000-module-cache \
  Tools/SignUpdate/main.swift Sources/IPRC1000Adapter/UpdateSignature.swift \
  -o /private/tmp/iprc-sign-update
/private/tmp/iprc-sign-update generate "$IPRC1000_UPDATE_KEY"
```

后续构建沿用同一份私钥。保存离线备份并限制访问，私钥禁止进入仓库、安装包和发布附件。传入仓库外的绝对路径 IPRC1000_UPDATE_KEY，运行上面的双版本打包脚本即可在两版内嵌公钥并生成 GitHub 版的 .pkg.sig。发布时使用与 Info.plist 一致的 vX.Y.Z 标签，上传 IPRC1000-GitHub-AdHoc.pkg 和 IPRC1000-GitHub-AdHoc.pkg.sig，保留文件名。没有内置公钥的历史版本须手动安装一次带公钥版本。未指定密钥时仍可构建，但只能提示可用更新和发布页。

## 按需服务

App/local.iprc1000.capture.plist 随包放入 Contents/Library/LaunchDaemons。服务与前台端均使用同一个可执行文件。连接两端要求相同签名标识及当前架构 CDHash，服务另核对控制台用户。接口只接收一个 12 位大写十六进制蓝牙地址，返回单次会话套接字。普通模式与临时认证模式均不需要注册此服务。独占会话结束后子进程应退出。升级时先结束旧会话，若系统保留了旧注册，先取消注册，再用新版本重新注册。

[统一验收清单](ACCEPTANCE_0.7.md)
