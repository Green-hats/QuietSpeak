import SwiftUI

struct ConnectionSheet: View {
    @EnvironmentObject var client: ClientModel
    @Environment(\.dismiss) private var dismiss
    let bookmark: ServerBookmark?
    let isNew: Bool
    @State private var name = ""
    @State private var address = ""
    @State private var nickname = ""
    @State private var password = ""
    @State private var remember = false
    @State private var validation: String?
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("名称", text: $name, prompt: Text("服务器名称"))
                    TextField("服务器地址", text: $address, prompt: Text("域名或 IP:9987"))
                        .focused($addressFocused)
                    TextField("昵称", text: $nickname, prompt: Text("昵称"))
                } header: {
                    Text(isNew ? "添加服务器" : "连接服务器")
                } footer: {
                    Text("默认端口 9987，支持 ts3server:// 链接与 IPv6 地址。")
                }

                Section("安全") {
                    SecureField("服务器密码", text: $password, prompt: Text("没有密码可留空"))
                    Toggle("在钥匙串中记住密码", isOn: $remember)
                }

                if let validation {
                    Section {
                        Label(validation, systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack(spacing: 10) {
                Text("连接时默认关闭麦克风")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { save(connect: false) }
                Button("连接") { save(connect: true) }
                    .glassActionButton(prominent: true)
                    .tint(Palette.accent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(client.busy)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            name = bookmark?.name ?? ""
            address = bookmark?.address ?? ""
            nickname = bookmark?.nickname ?? "Guest"
            if let bookmark, let stored = SecureStore.read("password-\(bookmark.id)") {
                password = stored
                remember = true
            }
            addressFocused = true
        }
    }

    private func save(connect: Bool) {
        do {
            let item = try client.saveBookmark(
                id: isNew ? nil : bookmark?.id, name: name, address: address, nickname: nickname,
                password: password, rememberPassword: remember)
            if connect { client.connect(item, password: password) }
            dismiss()
        } catch { validation = error.localizedDescription }
    }
}

struct SettingsSheet: View {
    @EnvironmentObject var client: ClientModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("说话方式", selection: $client.talkMode) {
                        ForEach(TalkMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: client.talkMode) {
                        client.holding = false
                        client.updateAudio()
                    }
                } header: {
                    Text("语音设置")
                } footer: {
                    Text(
                        client.talkMode == .pushToTalk
                            ? "开启麦克风后，按住底部按钮或 ⌥ Option 说话。键盘快捷键仅在轻语位于前台时生效。"
                            : "开启麦克风后持续发送语音。"
                    )
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("播放音量")
                            Spacer()
                            Text("\(Int(client.volume * 100))%")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $client.volume, in: 0...1.5)
                            .onChange(of: client.volume) {
                                client.updateAudio()
                            }
                    }
                    LabeledContent("输出设备") {
                        HStack(spacing: 10) {
                            Text(client.outputDevice)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button(client.testingSpeakers ? "播放中…" : "测试扬声器") {
                                client.testSpeakers()
                            }
                            .controlSize(.small)
                            .disabled(client.testingSpeakers)
                        }
                    }
                } header: {
                    Text("播放与设备")
                } footer: {
                    Text("音频使用系统默认设备，可在“系统设置 → 声音”中切换；切换后如无声音请重新连接。")
                }

                if let warning = client.audioWarning {
                    Section {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Text(
                    "轻语 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")"
                )
                .font(.caption)
                .foregroundStyle(.tertiary)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .glassActionButton(prominent: true)
                    .tint(Palette.accent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
