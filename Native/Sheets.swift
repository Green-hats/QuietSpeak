import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ConnectionSheet: View {
    @EnvironmentObject var client: ClientModel
    @Environment(\.dismiss) private var dismiss
    let bookmark: ServerBookmark?
    let isNew: Bool
    var deepLink: DeepLinkRequest? = nil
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
            if let deepLink {
                name = deepLink.name
                address = deepLink.address
                nickname =
                    deepLink.nickname.isEmpty
                    ? (client.selectedServer?.nickname ?? "Guest") : deepLink.nickname
                password = deepLink.password
                remember = false
            } else {
                name = bookmark?.name ?? ""
                address = bookmark?.address ?? ""
                nickname = bookmark?.nickname ?? "Guest"
                if let bookmark, let stored = SecureStore.read("password-\(bookmark.id)") {
                    password = stored
                    remember = true
                }
            }
            addressFocused = true
        }
    }

    private func save(connect: Bool) {
        do {
            let item = try client.saveBookmark(
                id: isNew ? nil : bookmark?.id, name: name, address: address, nickname: nickname,
                password: password, rememberPassword: remember)
            if connect {
                client.connect(
                    item, password: password,
                    targetChannelName: deepLink?.channelName,
                    targetChannelID: deepLink?.channelID,
                    targetChannelPassword: deepLink?.channelPassword)
            }
            dismiss()
        } catch { validation = error.localizedDescription }
    }
}

struct SettingsSheet: View {
    @EnvironmentObject var client: ClientModel
    @Environment(\.dismiss) private var dismiss
    @State private var identityError: String?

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
                        client.setInputMonitoring(client.talkMode == .voiceActivity)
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
                    } else if client.talkMode == .voiceActivity {
                        VadThresholdControl(
                            level: client.inputLevel,
                            active: client.inputLevelActive,
                            threshold: Binding(
                                get: { client.vadThreshold },
                                set: { client.setVadThreshold($0) }
                            ),
                            hasMicPermission: client.hasMicrophonePermission,
                            onAuthorizeMic: { client.authorizeMicrophoneForMeter() }
                        )
                    }

                    Toggle(
                        "麦克风降噪",
                        isOn: Binding(
                            get: { client.noiseSuppressionEnabled },
                            set: { client.setNoiseSuppressionEnabled($0) }
                        )
                    )

                    Toggle(
                        "提示音",
                        isOn: Binding(
                            get: { client.soundCuesEnabled },
                            set: { client.setSoundCuesEnabled($0) }
                        )
                    )

                    Toggle(
                        "后台通知",
                        isOn: Binding(
                            get: { client.notificationsEnabled },
                            set: { client.setNotificationsEnabled($0) }
                        )
                    )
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

                Section("身份") {
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Text(client.identitySummary?.shortUID ?? "未创建")
                                .font(.callout.monospaced())
                                .foregroundStyle(
                                    client.identitySummary == nil ? .secondary : .primary
                                )
                                .lineLimit(1)
                            if let level = client.identitySummary?.level {
                                Text("Lv.\(level)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(.quaternary.opacity(0.6), in: Capsule())
                            }
                        }
                        Spacer()
                        Button("导入…") { importIdentity() }
                            .controlSize(.small)
                            .tint(.primary)
                            .disabled(client.busy)
                        Button("导出…") { exportIdentity() }
                            .controlSize(.small)
                            .tint(.primary)
                    }
                }

                if let warning = identityError ?? client.audioWarning {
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
            identityError = nil
            client.refreshAudioDevices()
            client.refreshInputMonitoringPermission()
            client.refreshMicrophonePermission()
            client.refreshIdentitySummary()
            client.setInputMonitoring(client.talkMode == .voiceActivity)
        }
        .onDisappear {
            client.recordingShortcut = false
            client.setInputMonitoring(false)
        }
    }

    private func defaultDeviceLabel(_ name: String) -> String {
        if name.isEmpty || name == "系统默认" || name.hasPrefix("系统默认") || name.hasPrefix("无可用") {
            return "系统默认"
        }
        return "系统默认（\(name)）"
    }

    private func importIdentity() {
        identityError = nil
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.plainText, .json]
        if let ini = UTType(filenameExtension: "ini") { types.insert(ini, at: 0) }
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try client.importIdentity(from: url)
        } catch {
            identityError = error.localizedDescription
        }
    }

    private func exportIdentity() {
        identityError = nil
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "QuietSpeak-identity.ini"
        if let ini = UTType(filenameExtension: "ini") {
            panel.allowedContentTypes = [ini]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try client.exportIdentity(to: url)
        } catch {
            identityError = error.localizedDescription
        }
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

private struct VadThresholdControl: View {
    let level: Double
    let active: Bool
    @Binding var threshold: Double
    let hasMicPermission: Bool
    let onAuthorizeMic: () -> Void
    @State private var dragging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("触发阈值")
                Spacer()
                if !hasMicPermission {
                    Button("授权麦克风", action: onAuthorizeMic)
                        .controlSize(.small)
                        .tint(.primary)
                }
                Text("\(Int((threshold * 100).rounded()))%")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                let clampedLevel = min(max(level, 0), 1)
                let clampedThreshold = min(max(threshold, 0.05), 0.95)
                let thumbX = width * clampedThreshold

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.09))
                        .frame(height: 8)

                    Capsule()
                        .fill(active ? Palette.speaking : Color.primary.opacity(0.32))
                        .frame(
                            width: max(width * clampedLevel, clampedLevel > 0.005 ? 6 : 0),
                            height: 8
                        )
                        .animation(.linear(duration: 0.06), value: clampedLevel)
                        .animation(.easeOut(duration: 0.12), value: active)

                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 6, height: 18)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5)
                        )
                        .shadow(color: Color.black.opacity(0.28), radius: 2, y: 1)
                        .scaleEffect(dragging ? 1.08 : 1.0)
                        .position(x: thumbX, y: proxy.size.height / 2)
                        .animation(.snappy(duration: 0.12), value: dragging)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            dragging = true
                            let ratio = Double(value.location.x / width)
                            threshold = AppPreferences.clampVadThreshold(ratio)
                        }
                        .onEnded { _ in
                            dragging = false
                        }
                )
            }
            .frame(height: 22)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("触发阈值 \(Int((threshold * 100).rounded()))%")
    }
}
