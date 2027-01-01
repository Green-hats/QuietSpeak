# QuietSpeak 0.4.1

轻语，原生 macOS TeamSpeak 3 客户端。

- 麦克风 AI 降噪（RNNoise）：纯软件 48 kHz 实时神经网络降噪，有效过滤键盘声、风扇声与环境底噪，完全不改动系统输出采样率或影响游戏音质，并在设置页提供“麦克风降噪”开关。

## 下载与安装

- `QuietSpeak-0.4.1-macOS-arm64.dmg`：Apple Silicon（M 系列芯片）。
- `QuietSpeak-0.4.1-macOS-x86_64.dmg`：Intel Mac。
- `QuietSpeak-0.4.1-source.zip`：完整源码与第三方许可证。
- `SHA256SUMS.txt`：以上文件的 SHA-256 校验值。

需要 macOS 14+。打开 DMG，将 `QuietSpeak.app` 拖入“应用程序”，弹出磁盘映像后从“应用程序”打开。运行无需 Rust 或 Homebrew；首次开启麦克风需要授予系统权限，开启全局按键说话需授予“输入监控”权限。

## 验证与限制

双架构构建会执行检查、测试，并挂载 DMG 验证 App 的签名、架构和安装快捷方式。Intel 实机、蓝牙及更多系统版本仍需进一步验收。

App 使用 ad-hoc 签名，尚未进行 Developer ID 签名和公证。语音仅支持 OpusVoice / OpusMusic；暂不支持回声消除、文件传输与服务器权限管理。
