# QuietSpeak 0.4.0

轻语，原生 macOS TeamSpeak 3 客户端。

- 私信发送与戳一下（Poke）：通过成员胶囊或右键菜单即可发送私信或戳一下对方；收到私信支持一键回复，收到 Poke 时自动响起提示音并弹出轻量浮条。
- 后台系统通知与菜单栏状态增强：后台收到私信、Poke 或断线时推送原生 macOS 通知；菜单栏图标直观反映开麦、说话与耳机静音状态，并支持直接在菜单栏切换说话方式。
- `ts3server://` 链接接管：点击任意 TS3 邀请链接即可唤起轻语并自动填充连接信息与目标频道。
- 身份导入 / 导出：设置页支持查看当前身份 UID 与等级，兼容导入/导出官方 TeamSpeak 3 `.ini` 身份文件，无缝迁移服务器权限组。

## 下载与安装

- `QuietSpeak-0.4.0-macOS-arm64.dmg`：Apple Silicon（M 系列芯片）。
- `QuietSpeak-0.4.0-macOS-x86_64.dmg`：Intel Mac。
- `QuietSpeak-0.4.0-source.zip`：完整源码与第三方许可证。
- `SHA256SUMS.txt`：以上文件的 SHA-256 校验值。

需要 macOS 14+。打开 DMG，将 `QuietSpeak.app` 拖入“应用程序”，弹出磁盘映像后从“应用程序”打开。运行无需 Rust 或 Homebrew；首次开启麦克风需要授予系统权限，开启全局按键说话需授予“输入监控”权限。

## 验证与限制

双架构构建会执行检查、测试，并挂载 DMG 验证 App 的签名、架构和安装快捷方式。Intel 实机、蓝牙及更多系统版本仍需进一步验收。

App 使用 ad-hoc 签名，尚未进行 Developer ID 签名和公证。语音仅支持 OpusVoice / OpusMusic；暂不支持回声消除、文件传输与服务器权限管理。
