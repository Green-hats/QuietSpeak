# QuietSpeak 0.3.0

轻语，原生 macOS TeamSpeak 3 客户端。

- 语音激活（自动感应）：新增“自动感应”说话方式，内置能量门限、迟滞防抖与尾音保持；设置页提供一体化实时麦克风电平条与可拖动触发阈值。
- 极简提示音：按键说话按下/松开、频道成员进出、耳机静音切换及连接/断线时播放克制的合成提示音，可在语音设置中随时开关。

## 下载与安装

- `QuietSpeak-0.3.0-macOS-arm64.dmg`：Apple Silicon（M 系列芯片）。
- `QuietSpeak-0.3.0-macOS-x86_64.dmg`：Intel Mac。
- `QuietSpeak-0.3.0-source.zip`：完整源码与第三方许可证。
- `SHA256SUMS.txt`：以上文件的 SHA-256 校验值。

需要 macOS 14+。打开 DMG，将 `QuietSpeak.app` 拖入“应用程序”，弹出磁盘映像后从“应用程序”打开。运行无需 Rust 或 Homebrew；首次开启麦克风需要授予系统权限，开启全局按键说话需授予“输入监控”权限。

## 验证与限制

双架构构建会执行检查、测试，并挂载 DMG 验证 App 的签名、架构和安装快捷方式。Intel 实机、蓝牙及更多系统版本仍需进一步验收。

App 使用 ad-hoc 签名，尚未进行 Developer ID 签名和公证。语音仅支持 OpusVoice / OpusMusic；暂不支持回声消除、私信发送、文件传输、权限管理和身份导入。
