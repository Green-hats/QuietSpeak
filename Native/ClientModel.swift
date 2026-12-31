import AVFoundation
import AppKit
import CoreGraphics
import SwiftUI

@_silgen_name("qs_initialize") private func coreInitialize()
@_silgen_name("qs_command") private func coreCommand(_ json: UnsafePointer<CChar>)
@_silgen_name("qs_poll") private func corePoll() -> UnsafeMutablePointer<CChar>
@_silgen_name("qs_free_string") private func coreFree(_ pointer: UnsafeMutablePointer<CChar>)

enum ConnectionStatus {
    case offline, connecting, connected, reconnecting
    var label: String {
        switch self {
        case .offline: "未连接"
        case .connecting: "正在连接"
        case .connected: "已连接"
        case .reconnecting: "正在重连"
        }
    }
}
enum TalkMode: String, CaseIterable, Identifiable {
    case pushToTalk = "按键说话"
    case openMic = "持续说话"
    var id: String { rawValue }
}

extension PTTModifier {
    fileprivate var nsModifierFlag: NSEvent.ModifierFlags {
        switch self {
        case .option: .option
        case .control: .control
        case .shift: .shift
        case .command: .command
        }
    }
}

@MainActor final class ClientModel: ObservableObject {
    @Published var bookmarks: [ServerBookmark]
    @Published var selectedBookmark: UUID?
    @Published var activeBookmark: UUID?
    @Published var status: ConnectionStatus = .offline
    @Published var statusDetail = "选择服务器"
    @Published var serverName = "轻语"
    @Published var channels: [Channel] = []
    @Published var members: [Member] = []
    @Published var messages: [ChatMessage] = []
    @Published var ownID: UInt16 = 0
    @Published var currentChannel: UInt64 = 0
    @Published var selectedChannel: UInt64?
    @Published var microphoneEnabled = false
    @Published var deafened = false
    @Published var holding = false
    @Published var canSendAudio = false
    @Published var talkMode: TalkMode
    @Published var volume: Double
    @Published var speaking: Set<UInt16> = []
    @Published var showConnection = false
    @Published var showSettings = false
    @Published var error: String?
    @Published var audioWarning: String?
    @Published var outputDevice = "系统默认"
    @Published var inputDevices: [AudioDeviceOption] = []
    @Published var outputDevices: [AudioDeviceOption] = []
    @Published var defaultInputDevice = "系统默认"
    @Published var defaultOutputDevice = "系统默认"
    @Published var selectedInputDeviceID: String
    @Published var selectedOutputDeviceID: String
    @Published var pttShortcut: PTTShortcut
    @Published var globalPushToTalk: Bool
    @Published var hasInputMonitoringPermission = false
    @Published var recordingShortcut = false {
        didSet {
            if recordingShortcut { setHolding(false) }
        }
    }
    @Published var memberVolumes: [String: Double]
    @Published var testingSpeakers = false
    private var previousMemberVolumes: [String: Double] = [:]
    private var syncedClientVolumes: [UInt16: Double] = [:]
    private var speakerTimes: [UInt16: Date] = [:]
    private var timer: Timer?
    private var localEventMonitor: Any?
    private var globalEventMonitor: Any?
    private var inactiveObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?
    private var permissionRequest = UUID()
    private var lastAudio: String?
    private var welcomed = false
    private var followJoinedChannel = true

    init() {
        let defaults = UserDefaults.standard
        let loadedBookmarks: [ServerBookmark]
        if let data = defaults.data(forKey: "bookmarks"),
            let saved = try? JSONDecoder().decode([ServerBookmark].self, from: data)
        {
            loadedBookmarks = saved
        } else {
            loadedBookmarks = []
        }
        bookmarks = loadedBookmarks
        selectedBookmark = loadedBookmarks.first?.id

        if let savedMode = defaults.string(forKey: AppPreferences.talkModeKey),
            let parsedMode = TalkMode(rawValue: savedMode)
        {
            talkMode = parsedMode
        } else {
            talkMode = .pushToTalk
        }
        if defaults.object(forKey: AppPreferences.volumeKey) != nil {
            volume = AppPreferences.clampVolume(defaults.double(forKey: AppPreferences.volumeKey))
        } else {
            volume = 1.0
        }
        selectedInputDeviceID = defaults.string(forKey: AppPreferences.inputDeviceKey) ?? ""
        selectedOutputDeviceID = defaults.string(forKey: AppPreferences.outputDeviceKey) ?? ""
        if let shortcutData = defaults.data(forKey: AppPreferences.pttShortcutKey),
            let savedShortcut = try? JSONDecoder().decode(PTTShortcut.self, from: shortcutData)
        {
            pttShortcut = savedShortcut
        } else {
            pttShortcut = .defaultOption
        }
        globalPushToTalk = defaults.bool(forKey: AppPreferences.globalPTTKey)
        if let volData = defaults.data(forKey: AppPreferences.memberVolumesKey),
            let savedVolumes = try? JSONDecoder().decode([String: Double].self, from: volData)
        {
            memberVolumes = savedVolumes.mapValues { AppPreferences.clampMemberVolume($0) }
        } else {
            memberVolumes = [:]
        }

        coreInitialize()
        sendAudioDevices()

        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer?.tolerance = 0.015

        hasInputMonitoringPermission = CGPreflightListenEventAccess()
        configureKeyMonitors()

        inactiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if !self.globalPushToTalk || !self.hasInputMonitoringPermission {
                    self.setHolding(false)
                }
            }
        }
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshInputMonitoringPermission() }
        }
    }

    var selectedServer: ServerBookmark? { bookmarks.first { $0.id == selectedBookmark } }
    var busy: Bool { status != .offline }
    var connected: Bool { status == .connected }
    var selected: Channel? { channels.first { $0.id == selectedChannel } }
    var joined: Channel? { channels.first { $0.id == currentChannel } }
    var microphoneRequested: Bool {
        connected && microphoneEnabled && !deafened && (talkMode == .openMic || holding)
    }
    var transmitting: Bool { microphoneRequested && canSendAudio }
    var canChat: Bool { connected && selectedChannel == currentChannel }
    var visibleMessages: [ChatMessage] {
        messages.filter { $0.scope != "channel" || $0.channel == selectedChannel }
    }
    var visibleMembers: [Member] {
        members.filter { $0.channel == selectedChannel }.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func saveBookmarks() {
        if let data = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(data, forKey: "bookmarks")
        }
    }
    func saveBookmark(
        id: UUID?, name: String, address: String, nickname: String, password: String,
        rememberPassword: Bool
    ) throws -> ServerBookmark {
        let address = try ConnectionAddress.normalize(address)
        let nickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !nickname.isEmpty, nickname.count <= 30, nickname.utf8.count <= 64 else {
            throw InputError("昵称需要为 1–30 个字符，且不超过 64 字节")
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = ServerBookmark(
            id: id ?? UUID(),
            name: trimmedName.isEmpty ? address : trimmedName,
            address: address, nickname: nickname)
        if let index = bookmarks.firstIndex(where: { $0.id == item.id }) {
            bookmarks[index] = item
        } else {
            bookmarks.append(item)
        }
        selectedBookmark = item.id
        saveBookmarks()
        if !SecureStore.save(rememberPassword ? password : "", account: "password-\(item.id)") {
            throw InputError("钥匙串无法保存密码；服务器收藏已保存")
        }
        return item
    }
    func removeBookmark(_ item: ServerBookmark) {
        bookmarks.removeAll { $0.id == item.id }
        _ = SecureStore.save("", account: "password-\(item.id)")
        if selectedBookmark == item.id { selectedBookmark = bookmarks.first?.id }
        saveBookmarks()
    }

    // MARK: - Settings & Devices

    func persistTalkMode() {
        UserDefaults.standard.set(talkMode.rawValue, forKey: AppPreferences.talkModeKey)
        holding = false
        updateAudio()
    }

    func persistVolume() {
        let clamped = AppPreferences.clampVolume(volume)
        if volume != clamped { volume = clamped }
        UserDefaults.standard.set(clamped, forKey: AppPreferences.volumeKey)
        updateAudio()
    }

    func refreshAudioDevices() {
        send(["op": "listDevices"])
    }

    func setInputDevice(_ id: String) {
        guard selectedInputDeviceID != id else { return }
        selectedInputDeviceID = id
        UserDefaults.standard.set(id, forKey: AppPreferences.inputDeviceKey)
        sendAudioDevices()
    }

    func setOutputDevice(_ id: String) {
        guard selectedOutputDeviceID != id else { return }
        selectedOutputDeviceID = id
        UserDefaults.standard.set(id, forKey: AppPreferences.outputDeviceKey)
        sendAudioDevices()
    }

    private func sendAudioDevices() {
        var payload: [String: Any] = ["op": "audioDevices"]
        if !selectedInputDeviceID.isEmpty { payload["input"] = selectedInputDeviceID }
        if !selectedOutputDeviceID.isEmpty { payload["output"] = selectedOutputDeviceID }
        send(payload)
    }

    func setPTTShortcut(_ shortcut: PTTShortcut) {
        guard pttShortcut != shortcut else { return }
        setHolding(false)
        pttShortcut = shortcut
        if let data = try? JSONEncoder().encode(shortcut) {
            UserDefaults.standard.set(data, forKey: AppPreferences.pttShortcutKey)
        }
    }

    func setGlobalPushToTalk(_ enabled: Bool) {
        globalPushToTalk = enabled
        UserDefaults.standard.set(enabled, forKey: AppPreferences.globalPTTKey)
        if enabled {
            hasInputMonitoringPermission = CGPreflightListenEventAccess()
            if !hasInputMonitoringPermission {
                _ = CGRequestListenEventAccess()
                hasInputMonitoringPermission = CGPreflightListenEventAccess()
            }
        } else {
            setHolding(false)
        }
        configureKeyMonitors()
    }

    func refreshInputMonitoringPermission() {
        let granted = CGPreflightListenEventAccess()
        if hasInputMonitoringPermission != granted {
            hasInputMonitoringPermission = granted
            configureKeyMonitors()
        }
    }

    func authorizeInputMonitoring() {
        _ = CGRequestListenEventAccess()
        refreshInputMonitoringPermission()
        if !hasInputMonitoringPermission {
            openInputMonitoringSettings()
        }
    }

    func openInputMonitoringSettings() {
        if let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
        {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Per-member volume & local mute

    func memberVolume(for member: Member) -> Double {
        memberVolumes[member.persistentKey] ?? 1.0
    }

    func isMemberLocallyMuted(_ member: Member) -> Bool {
        memberVolume(for: member) <= 0.001
    }

    func setMemberVolume(_ value: Double, for member: Member) {
        guard member.id != ownID else { return }
        let clamped = AppPreferences.clampMemberVolume(value)
        let key = member.persistentKey
        if clamped > 0.001 {
            previousMemberVolumes[key] = clamped
        }
        if abs(clamped - 1.0) < 0.005 {
            memberVolumes.removeValue(forKey: key)
        } else {
            memberVolumes[key] = clamped
        }
        persistMemberVolumes()
        if connected {
            let effective = abs(clamped - 1.0) < 0.005 ? 1.0 : clamped
            send(["op": "clientVolume", "client": member.id, "volume": effective])
            syncedClientVolumes[member.id] = effective
        }
    }

    func toggleMemberLocalMute(_ member: Member) {
        guard member.id != ownID else { return }
        if isMemberLocallyMuted(member) {
            let restored = previousMemberVolumes[member.persistentKey] ?? 1.0
            setMemberVolume(restored > 0.05 ? restored : 1.0, for: member)
        } else {
            let current = memberVolume(for: member)
            if current > 0.001 { previousMemberVolumes[member.persistentKey] = current }
            setMemberVolume(0.0, for: member)
        }
    }

    private func persistMemberVolumes() {
        if let data = try? JSONEncoder().encode(memberVolumes) {
            UserDefaults.standard.set(data, forKey: AppPreferences.memberVolumesKey)
        }
    }

    private func syncMemberVolumes() {
        guard connected else { return }
        let activeIDs = Set(members.map(\.id))
        syncedClientVolumes = syncedClientVolumes.filter { activeIDs.contains($0.key) }
        for member in members where member.id != ownID {
            let target = memberVolume(for: member)
            let synced = syncedClientVolumes[member.id]
            if synced != target && (abs(target - 1.0) >= 0.005 || synced != nil) {
                send(["op": "clientVolume", "client": member.id, "volume": target])
                syncedClientVolumes[member.id] = target
            }
        }
    }

    // MARK: - Key Monitors

    private func configureKeyMonitors() {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }

        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let type = event.type
            let flags = event.modifierFlags
            let keyCode: UInt16 = (type == .keyDown || type == .keyUp) ? event.keyCode : 0
            let isRepeat = (type == .keyDown || type == .keyUp) ? event.isARepeat : false
            var consume = false
            MainActor.assumeIsolated {
                if let self {
                    consume = self.handleKeyEvent(
                        type: type, flags: flags, keyCode: keyCode, isRepeat: isRepeat,
                        isGlobal: false)
                }
            }
            return consume ? nil : event
        }

        if globalPushToTalk && hasInputMonitoringPermission {
            globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) {
                [weak self] event in
                let type = event.type
                let flags = event.modifierFlags
                let keyCode: UInt16 = (type == .keyDown || type == .keyUp) ? event.keyCode : 0
                let isRepeat = (type == .keyDown || type == .keyUp) ? event.isARepeat : false
                Task { @MainActor in
                    _ = self?.handleKeyEvent(
                        type: type, flags: flags, keyCode: keyCode, isRepeat: isRepeat,
                        isGlobal: true)
                }
            }
        }
    }

    private func isTypingInTextInput() -> Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        return responder is NSTextView || responder is NSText
    }

    private func handleKeyEvent(
        type: NSEvent.EventType, flags: NSEvent.ModifierFlags, keyCode: UInt16, isRepeat: Bool,
        isGlobal: Bool
    ) -> Bool {
        guard !recordingShortcut, talkMode == .pushToTalk else { return false }

        if let modifier = pttShortcut.modifier, pttShortcut.keyCode == nil {
            guard type == .flagsChanged else { return false }
            let relevant = flags.intersection([.option, .command, .control, .shift])
            let pressed = relevant == modifier.nsModifierFlag
            setHolding(pressed, requireActiveApp: !isGlobal)
            return false
        }

        guard let targetCode = pttShortcut.keyCode else { return false }
        guard type == .keyDown || type == .keyUp, keyCode == targetCode else { return false }

        if !isGlobal && isTypingInTextInput() {
            return false
        }

        let armed = connected && microphoneEnabled && !deafened
        if type == .keyDown {
            if !isRepeat {
                setHolding(true, requireActiveApp: !isGlobal)
            }
            return !isGlobal && armed
        }
        if type == .keyUp {
            setHolding(false, requireActiveApp: false)
            return !isGlobal && armed
        }
        return false
    }

    // MARK: - Connection & Audio

    func connect(_ item: ServerBookmark, password: String = "") {
        guard !busy else { return }
        do {
            let address = try ConnectionAddress.normalize(item.address)
            channels = []
            members = []
            messages = []
            speaking = []
            speakerTimes = [:]
            syncedClientVolumes = [:]
            ownID = 0
            currentChannel = 0
            selectedChannel = nil
            microphoneEnabled = false
            holding = false
            deafened = false
            canSendAudio = false
            audioWarning = nil
            error = nil
            welcomed = false
            followJoinedChannel = true
            lastAudio = nil
            status = .connecting
            statusDetail = "正在连接 \(item.address)…"
            activeBookmark = item.id
            selectedBookmark = item.id
            send([
                "op": "connect", "address": address, "nickname": item.nickname,
                "password": password,
                "identity": SecureStore.read("identity") ?? "",
            ])
        } catch { self.error = error.localizedDescription }
    }
    func disconnect() {
        permissionRequest = UUID()
        microphoneEnabled = false
        holding = false
        updateAudio()
        send(["op": "disconnect"])
        statusDetail = "正在断开连接…"
    }
    func join(channel id: UInt64, password: String = "") {
        guard connected, id != currentChannel else { return }
        followJoinedChannel = true
        send(["op": "join", "channel": id, "password": password])
    }
    func joinSelected(password: String = "") {
        guard let selectedChannel else { return }
        join(channel: selectedChannel, password: password)
    }
    func sendChat(_ text: String) {
        guard canChat else { return }
        send(["op": "chat", "text": text])
    }
    func toggleMicrophone() {
        if microphoneEnabled {
            permissionRequest = UUID()
            microphoneEnabled = false
            holding = false
            updateAudio()
            return
        }
        guard connected else { return }
        let request = UUID()
        permissionRequest = request
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            microphoneEnabled = true
            deafened = false
            updateAudio()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor in
                    guard let self, self.permissionRequest == request, self.connected else {
                        return
                    }
                    if granted {
                        self.microphoneEnabled = true
                        self.deafened = false
                        self.updateAudio()
                    } else {
                        self.audioWarning = "麦克风权限未开启。可在系统设置 → 隐私与安全性 → 麦克风中允许轻语。"
                    }
                }
            }
        default: audioWarning = "麦克风权限未开启。可在系统设置 → 隐私与安全性 → 麦克风中允许轻语。"
        }
    }
    func toggleDeafen() {
        deafened.toggle()
        holding = false
        updateAudio()
    }
    func testSpeakers() {
        guard !testingSpeakers else { return }
        guard volume > 0 else {
            audioWarning = "当前播放音量为 0%"
            return
        }
        audioWarning = nil
        testingSpeakers = true
        send(["op": "testOutput", "volume": volume])
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            testingSpeakers = false
        }
    }
    func setHolding(_ value: Bool, requireActiveApp: Bool = false) {
        guard talkMode == .pushToTalk else { return }
        let activeAppOK = !requireActiveApp || NSApp.isActive
        let next = value && microphoneEnabled && !deafened && connected && activeAppOK
        if holding != next {
            holding = next
            updateAudio()
        }
    }
    func updateAudio() {
        let payload: [String: Any] = [
            "op": "audio", "microphone": microphoneRequested, "deafened": deafened,
            "volume": volume,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: .sortedKeys),
            let string = String(data: data, encoding: .utf8), string != lastAudio
        else { return }
        lastAudio = string
        string.withCString { coreCommand($0) }
    }
    func shutdown() {
        microphoneEnabled = false
        holding = false
        updateAudio()
        send(["op": "disconnect"])
        if let localEventMonitor { NSEvent.removeMonitor(localEventMonitor) }
        if let globalEventMonitor { NSEvent.removeMonitor(globalEventMonitor) }
        if let inactiveObserver { NotificationCenter.default.removeObserver(inactiveObserver) }
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        timer?.invalidate()
    }
    private func send(_ payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
            let json = String(data: data, encoding: .utf8)
        else { return }
        json.withCString { coreCommand($0) }
    }
    private func poll() {
        let pointer = corePoll()
        let isEmpty = pointer[0] == 91 && pointer[1] == 93 && pointer[2] == 0
        if isEmpty {
            coreFree(pointer)
        } else {
            let data = Data(String(cString: pointer).utf8)
            coreFree(pointer)
            if let events = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for event in events { accept(event) }
            }
        }
        if !speakerTimes.isEmpty {
            let now = Date()
            speakerTimes = speakerTimes.filter { now.timeIntervalSince($0.value) < 0.45 }
            let active = Set(speakerTimes.keys)
            if active != speaking { speaking = active }
        }
    }
    private func accept(_ event: [String: Any]) {
        switch event["type"] as? String {
        case "identity":
            if let value = event["value"] as? String, !SecureStore.save(value, account: "identity")
            {
                error = "身份未能保存到钥匙串，请允许轻语访问钥匙串后再连接。"
                disconnect()
            }
        case "connected":
            status = .connected
            statusDetail = "连接成功"
            syncedClientVolumes = [:]
            updateAudio()
            syncMemberVolumes()
        case "reconnecting":
            status = .reconnecting
            statusDetail = "连接中断，正在尝试重连…"
            microphoneEnabled = false
            holding = false
            canSendAudio = false
            lastAudio = nil
            syncedClientVolumes = [:]
            members = []
            channels = []
            speaking = []
            speakerTimes = [:]
        case "disconnected":
            status = .offline
            statusDetail = "已断开连接"
            microphoneEnabled = false
            holding = false
            canSendAudio = false
            activeBookmark = nil
            syncedClientVolumes = [:]
            members = []
            channels = []
            currentChannel = 0
            selectedChannel = nil
            speaking = []
            speakerTimes = [:]
        case "snapshot":
            guard let data = try? JSONSerialization.data(withJSONObject: event),
                let s = try? JSONDecoder().decode(Snapshot.self, from: data)
            else { return }
            let changed = currentChannel != s.currentChannel
            if serverName != s.server { serverName = s.server }
            if ownID != s.own { ownID = s.own }
            if changed { currentChannel = s.currentChannel }
            if channels != s.channels { channels = s.channels }
            if members != s.clients { members = s.clients }
            syncMemberVolumes()
            if changed {
                // Moving channels resets a held key and active capture.
                holding = false
                if microphoneEnabled {
                    microphoneEnabled = false
                    updateAudio()
                }
            }
            if selectedChannel == nil || followJoinedChannel && changed
                || !channels.contains(where: { $0.id == selectedChannel })
            {
                if selectedChannel != currentChannel { selectedChannel = currentChannel }
                followJoinedChannel = false
            }
            if !welcomed {
                welcomed = true
                if !s.welcome.isEmpty {
                    messages.append(
                        ChatMessage(
                            sender: "服务器", text: s.welcome, channel: 0, scope: "system",
                            outgoing: false))
                }
            }
        case "chat":
            guard let text = event["text"] as? String, let sender = event["sender"] as? String
            else { return }
            messages.append(
                ChatMessage(
                    sender: sender, text: text,
                    channel: (event["channel"] as? NSNumber)?.uint64Value ?? 0,
                    scope: event["scope"] as? String ?? "channel",
                    outgoing: event["outgoing"] as? Bool ?? false))
            if messages.count > 500 { messages.removeFirst(messages.count - 500) }
        case "talkPermission":
            let allowed = event["allowed"] as? Bool ?? false
            if canSendAudio != allowed { canSendAudio = allowed }
        case "speaking":
            if let id = (event["client"] as? NSNumber)?.uint16Value { speakerTimes[id] = Date() }
        case "status":
            if let message = event["message"] as? String, statusDetail != message {
                statusDetail = message
            }
        case "audioError":
            audioWarning = event["message"] as? String
            if event["capture"] as? Bool == true {
                microphoneEnabled = false
                holding = false
                updateAudio()
            }
        case "audioRecovered":
            if audioWarning != nil { audioWarning = nil }
        case "audioDevice":
            let deviceName = event["name"] as? String ?? "系统默认输出设备"
            if outputDevice != deviceName { outputDevice = deviceName }
        case "audioDevices":
            guard let data = try? JSONSerialization.data(withJSONObject: event),
                let payload = try? JSONDecoder().decode(AudioDevicesPayload.self, from: data)
            else { return }
            if inputDevices != payload.inputs { inputDevices = payload.inputs }
            if outputDevices != payload.outputs { outputDevices = payload.outputs }
            if defaultInputDevice != payload.defaultInput {
                defaultInputDevice = payload.defaultInput
            }
            if defaultOutputDevice != payload.defaultOutput {
                defaultOutputDevice = payload.defaultOutput
            }
            if selectedOutputDeviceID.isEmpty, outputDevice != payload.defaultOutput {
                outputDevice = payload.defaultOutput
            }
        case "error", "fatal": error = event["message"] as? String ?? "发生未知错误"
        default: break
        }
    }
}
