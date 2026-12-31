import AppKit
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
                Section(isNew ? "添加服务器" : "连接服务器") {
                    TextField("名称", text: $name, prompt: Text("服务器名称"))
                    TextField("地址", text: $address, prompt: Text("域名或 IP:9987"))
                        .focused($addressFocused)
                    TextField("昵称", text: $nickname, prompt: Text("昵称"))
                }

                Section("安全") {
                    SecureField("密码", text: $password, prompt: Text("可选"))
                    Toggle("记住密码", isOn: $remember)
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
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .tint(.primary)
                Button("保存") { save(connect: false) }
                    .tint(.primary)
                Button("连接") { save(connect: true) }
                    .glassActionButton(prominent: true)
                    .tint(Palette.accent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(client.busy)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 440)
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
                Section("语音") {
                    Picker("说话方式", selection: $client.talkMode) {
                        ForEach(TalkMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: client.talkMode) {
                        client.persistTalkMode()
                    }

                    if client.talkMode == .pushToTalk {
                        LabeledContent("快捷键") {
                            HStack(spacing: 6) {
                                ShortcutRecorderButton(
                                    shortcut: client.pttShortcut,
                                    isRecording: $client.recordingShortcut
                                ) { captured in
                                    client.setPTTShortcut(captured)
                                }
                                if client.pttShortcut != .defaultOption {
                                    Button {
                                        client.setPTTShortcut(.defaultOption)
                                    } label: {
                                        Image(systemName: "arrow.counterclockwise")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("恢复默认快捷键")
                                }
                            }
                        }

                        Toggle(
                            "全局按键说话",
                            isOn: Binding(
                                get: { client.globalPushToTalk },
                                set: { client.setGlobalPushToTalk($0) }
                            )
                        )

                        if client.globalPushToTalk && !client.hasInputMonitoringPermission {
                            LabeledContent("输入监控") {
                                Button("前往授权") {
                                    client.authorizeInputMonitoring()
                                }
                                .controlSize(.small)
                                .tint(.primary)
                            }
                        }
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("播放音量")
                            Spacer()
                            Text("\(Int((client.volume * 100).rounded()))%")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 10) {
                            Image(systemName: "speaker.fill")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Slider(value: $client.volume, in: 0...1.5)
                                .labelsHidden()
                                .onChange(of: client.volume) {
                                    client.persistVolume()
                                }
                            Image(systemName: "speaker.wave.3.fill")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Picker(
                        "输出设备",
                        selection: Binding(
                            get: { client.selectedOutputDeviceID },
                            set: { client.setOutputDevice($0) }
                        )
                    ) {
                        Text(defaultDeviceLabel(client.defaultOutputDevice)).tag("")
                        ForEach(client.outputDevices) { device in
                            Text(device.name).tag(device.id)
                        }
                        if !client.selectedOutputDeviceID.isEmpty,
                            !client.outputDevices.contains(where: {
                                $0.id == client.selectedOutputDeviceID
                            })
                        {
                            Text("不可用").tag(client.selectedOutputDeviceID)
                        }
                    }
                    .tint(.primary)

                    Picker(
                        "输入设备",
                        selection: Binding(
                            get: { client.selectedInputDeviceID },
                            set: { client.setInputDevice($0) }
                        )
                    ) {
                        Text(defaultDeviceLabel(client.defaultInputDevice)).tag("")
                        ForEach(client.inputDevices) { device in
                            Text(device.name).tag(device.id)
                        }
                        if !client.selectedInputDeviceID.isEmpty,
                            !client.inputDevices.contains(where: {
                                $0.id == client.selectedInputDeviceID
                            })
                        {
                            Text("不可用").tag(client.selectedInputDeviceID)
                        }
                    }
                    .tint(.primary)
                } header: {
                    HStack {
                        Text("设备")
                        Spacer()
                        Button {
                            client.refreshAudioDevices()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("刷新设备")
                    }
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
            .animation(.snappy(duration: 0.2), value: client.talkMode)
            .animation(.snappy(duration: 0.2), value: client.globalPushToTalk)

            Divider()

            HStack(spacing: 12) {
                Button(client.testingSpeakers ? "播放中…" : "测试扬声器") {
                    client.testSpeakers()
                }
                .tint(.primary)
                .disabled(client.testingSpeakers)

                Spacer()

                Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)

                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .glassActionButton(prominent: true)
                    .tint(Palette.accent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            client.refreshAudioDevices()
            client.refreshInputMonitoringPermission()
        }
        .onDisappear {
            client.recordingShortcut = false
        }
    }

    private func defaultDeviceLabel(_ name: String) -> String {
        if name.isEmpty || name == "系统默认" || name.hasPrefix("系统默认") || name.hasPrefix("无可用") {
            return "系统默认"
        }
        return "系统默认（\(name)）"
    }
}

private struct ShortcutRecorderButton: View {
    let shortcut: PTTShortcut
    @Binding var isRecording: Bool
    let onCapture: (PTTShortcut) -> Void
    @State private var monitor: Any?
    @State private var hovered = false

    var body: some View {
        Button {
            if isRecording {
                stopRecording()
            } else {
                startRecording()
            }
        } label: {
            Text(isRecording ? "按下按键…" : shortcut.displayName)
                .font(.callout.weight(.medium).monospacedDigit())
                .foregroundStyle(isRecording ? Palette.brand : Color.primary)
                .padding(.horizontal, 10)
                .frame(minWidth: 96)
                .frame(height: 24)
                .background(
                    isRecording
                        ? Palette.accent.opacity(0.14)
                        : Color.primary.opacity(hovered ? 0.09 : 0.055),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            isRecording
                                ? Palette.accent.opacity(0.75)
                                : Color.primary.opacity(hovered ? 0.2 : 0.12),
                            lineWidth: 0.75
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .onChange(of: isRecording) { _, recording in
            if !recording { removeMonitor() }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        removeMonitor()
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    stopRecording()
                    return nil
                }
                onCapture(.regularKey(keyCode: event.keyCode))
                stopRecording()
                return nil
            }
            if event.type == .flagsChanged {
                let flags = event.modifierFlags.intersection([.option, .control, .shift, .command])
                let captured: PTTModifier?
                switch flags {
                case .option: captured = .option
                case .control: captured = .control
                case .shift: captured = .shift
                case .command: captured = .command
                default: captured = nil
                }
                if let captured {
                    onCapture(.modifierKey(captured))
                    stopRecording()
                }
                return nil
            }
            return event
        }
    }

    private func stopRecording() {
        removeMonitor()
        if isRecording { isRecording = false }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
