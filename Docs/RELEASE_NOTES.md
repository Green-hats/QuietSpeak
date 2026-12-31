# QuietSpeak 0.1.9

轻语，原生 macOS TeamSpeak 3 客户端。

- 深入适配 macOS 26/27 Liquid Glass 设计规范：悬浮 `safeAreaBar` + `GlassEffectContainer` 液态玻璃语音控制条、交互式按住说话玻璃胶囊、`scrollEdgeEffectStyle(.soft)` 边缘过渡、`ToolbarSpacer` 原生工具栏分组、`.formStyle(.grouped)` 原生表单及 `.glass` / `.glassProminent` 按钮样式，同时保留 macOS 14–15 的 Material 回退。
- 修复调节播放音量时中断语音采集并高频发送服务器状态更新的问题；停止说话时发送 Opus 结束帧，并补充更多 CoreAudio 采样格式支持。
- 修复关闭主窗口后菜单栏“显示轻语”无法重新打开窗口、消息满 500 条后停止自动滚动、频道密码弹窗目标偏差、组合键误触发按键说话及频道主题间距等问题。
- 完善 `ts3server://` 地址解析（支持 `?port=` 查询参数与 IPv6）及非法地址校验。
- 升级 Rust 工具链至 1.101.0，更新 Cargo 依赖并同步第三方许可声明。

## 下载与安装

- `QuietSpeak-0.1.9-macOS-arm64.dmg`：Apple Silicon（M 系列芯片）。
- `QuietSpeak-0.1.9-macOS-x86_64.dmg`：Intel Mac。
- `QuietSpeak-0.1.9-source.zip`：完整源码与第三方许可证。
- `SHA256SUMS.txt`：以上文件的 SHA-256 校验值。

需要 macOS 14+。打开 DMG，将 `QuietSpeak.app` 拖入“应用程序”，弹出磁盘映像后从“应用程序”打开。运行无需 Rust 或 Homebrew；首次开启麦克风需要授予系统权限。

## 验证与限制

双架构构建会执行检查、测试，并挂载 DMG 验证 App 的签名、架构和安装快捷方式。Intel 实机、蓝牙及更多系统版本仍需进一步验收。

App 使用 ad-hoc 签名，尚未进行 Developer ID 签名和公证。语音仅支持 OpusVoice / OpusMusic；暂不支持全局按键说话、语音激活、回声消除、私信发送、文件传输、权限管理和身份导入。
