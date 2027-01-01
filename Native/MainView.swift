import AppKit
import SwiftUI

struct MainView: View {
    @State private var columnVisibility: NavigationSplitViewVisibility

    init() {
        switch UserDefaults.standard.string(forKey: "nativeSplitColumnState") {
        case "doubleColumn":
            _columnVisibility = State(initialValue: .doubleColumn)
        case "detailOnly":
            _columnVisibility = State(initialValue: .detailOnly)
        default:
            _columnVisibility = State(initialValue: .all)
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            ServersSidebarView()
                .navigationSplitViewColumnWidth(min: 170, ideal: 210, max: 280)
        } content: {
            ChannelListView()
                .navigationSplitViewColumnWidth(min: 190, ideal: 240, max: 320)
        } detail: {
            DetailWorkspaceView()
                .navigationSplitViewColumnWidth(min: 380, ideal: 640)
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: columnVisibility) { _, next in
            let encoded: String
            switch next {
            case .doubleColumn: encoded = "doubleColumn"
            case .detailOnly: encoded = "detailOnly"
            default: encoded = "all"
            }
            UserDefaults.standard.set(encoded, forKey: "nativeSplitColumnState")
        }
        .onReceive(NotificationCenter.default.publisher(for: .quietSpeakToggleChannels)) { _ in
            withAnimation {
                columnVisibility = columnVisibility == .detailOnly ? .doubleColumn : .detailOnly
            }
        }
        .background {
            AppSheetsAndAlertsHost()
        }
    }
}

private struct AppSheetsAndAlertsHost: View {
    @EnvironmentObject private var client: ClientModel

    var body: some View {
        Color.clear
            .sheet(
                isPresented: $client.showConnection,
                onDismiss: { client.pendingDeepLink = nil }
            ) {
                ConnectionSheet(
                    bookmark: client.pendingDeepLink == nil ? client.selectedServer : nil,
                    isNew: client.pendingDeepLink != nil,
                    deepLink: client.pendingDeepLink
                )
                .environmentObject(client)
            }
            .sheet(isPresented: $client.showSettings) {
                SettingsSheet().environmentObject(client)
            }
            .alert(
                "无法完成操作",
                isPresented: Binding(
                    get: { client.error != nil }, set: { if !$0 { client.error = nil } })
            ) {
                Button("好", role: .cancel) { client.error = nil }
            } message: {
                Text(client.error ?? "")
            }
    }
}

private struct ServersSidebarView: View {
    @EnvironmentObject private var client: ClientModel
    @State private var editing: ServerBookmark?
    @State private var adding = false

    var body: some View {
        List(selection: $client.selectedBookmark) {
            ForEach(client.bookmarks) { item in
                HStack(spacing: 10) {
                    Image(systemName: "server.rack")
                        .foregroundStyle(
                            client.activeBookmark == item.id && client.connected
                                ? Palette.brand : Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).lineLimit(1)
                        Text(client.activeBookmark == item.id ? client.status.label : item.address)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if client.activeBookmark == item.id, client.connected {
                        Circle().fill(Palette.speaking).frame(width: 6, height: 6)
                    }
                }
                .padding(.vertical, 3)
                .tag(item.id)
                .onTapGesture(count: 2) {
                    if !client.busy {
                        client.selectedBookmark = item.id
                        client.showConnection = true
                    }
                }
                .contextMenu {
                    Button("连接…") {
                        client.selectedBookmark = item.id
                        client.showConnection = true
                    }.disabled(client.busy)
                    Button("编辑…") { editing = item }
                    Button("移除收藏", role: .destructive) { client.removeBookmark(item) }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("服务器")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                adding = true
            } label: {
                Label("添加服务器", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
        .sheet(isPresented: $adding) {
            ConnectionSheet(bookmark: nil, isNew: true).environmentObject(client)
        }
        .sheet(item: $editing) { item in
            ConnectionSheet(bookmark: item, isNew: false).environmentObject(client)
        }
    }
}

private struct ChannelListView: View {
    @EnvironmentObject private var client: ClientModel
    @State private var lockedChannel: Channel?
    @State private var channelPassword = ""

    private var flatChannels: [(channel: Channel, depth: Int)] {
        var output: [(channel: Channel, depth: Int)] = []
        var seen: Set<UInt64> = []
        func walk(_ parent: UInt64, _ depth: Int) {
            for c in orderedChannels(client.channels, parent: parent) where !seen.contains(c.id) {
                seen.insert(c.id)
                output.append((c, depth))
                walk(c.id, depth + 1)
            }
        }
        walk(0, 0)
        for c in client.channels.sorted(by: { $0.id < $1.id }) where !seen.contains(c.id) {
            output.append((c, 0))
        }
        return output
    }

    private var memberCounts: [UInt64: Int] {
        var counts: [UInt64: Int] = [:]
        counts.reserveCapacity(client.members.count)
        for member in client.members {
            counts[member.channel, default: 0] += 1
        }
        return counts
    }

    var body: some View {
        let rows = flatChannels
        let counts = memberCounts
        VStack(spacing: 0) {
            if client.connected {
                VStack(alignment: .leading, spacing: 3) {
                    Text(client.serverName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text("\(client.channels.count) 个频道 · \(client.members.count) 位成员")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 10)
                .fixedSize(horizontal: false, vertical: true)

                Divider()
                    .padding(.horizontal, 14)
            }

            List(selection: $client.selectedChannel) {
                ForEach(rows, id: \.channel.id) { row in
                    channelRow(row.channel, depth: row.depth, count: counts[row.channel.id] ?? 0)
                        .tag(row.channel.id)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .hideTopScrollEdge()
        }
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.65))
        .navigationTitle(client.connected ? "频道" : "")
        .overlay {
            if client.channels.isEmpty {
                VStack(spacing: 10) {
                    if client.busy { ProgressView().controlSize(.small) }
                    Text(client.busy ? "正在加载…" : "暂无频道")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
                .allowsHitTesting(false)
            }
        }
        .alert(
            "频道密码",
            isPresented: Binding(
                get: { lockedChannel != nil },
                set: {
                    if !$0 {
                        lockedChannel = nil
                        channelPassword = ""
                    }
                })
        ) {
            SecureField("请输入频道密码", text: $channelPassword)
            Button("加入") {
                if let target = lockedChannel {
                    client.join(channel: target.id, password: channelPassword)
                }
                lockedChannel = nil
                channelPassword = ""
            }
            Button("取消", role: .cancel) {
                lockedChannel = nil
                channelPassword = ""
            }
        } message: {
            Text("加入 \(lockedChannel?.name ?? "")")
        }
    }

    private func channelRow(_ channel: Channel, depth: Int, count: Int) -> some View {
        let joined = client.currentChannel == channel.id
        return HStack(spacing: 8) {
            Image(systemName: joined ? "waveform" : "number")
                .foregroundStyle(joined ? Palette.brand : Color.secondary)
                .symbolEffect(.variableColor.iterative, isActive: joined && client.transmitting)
            Text(channel.name)
                .fontWeight(joined ? .medium : .regular)
                .lineLimit(1)
            Spacer(minLength: 4)
            if channel.locked {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if count > 0 {
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.quaternary.opacity(0.6), in: Capsule())
            }
        }
        .padding(.leading, CGFloat(min(depth, 4)) * 12)
        .padding(.vertical, 4)
        .listRowSeparator(.hidden)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            client.selectedChannel = channel.id
            join(channel)
        }
        .contextMenu {
            Button("加入频道") {
                client.selectedChannel = channel.id
                join(channel)
            }.disabled(!client.connected || joined)
        }
    }

    private func join(_ channel: Channel) {
        if channel.id == client.currentChannel { return }
        if channel.locked { lockedChannel = channel } else { client.join(channel: channel.id) }
    }
}

private struct DetailWorkspaceView: View {
    @EnvironmentObject private var client: ClientModel
    @State private var chatDraft = ""
    @State private var lockedChannel: Channel?
    @State private var channelPassword = ""
    @State private var pokeTarget: Member?
    @State private var pokeDraft = ""

    var body: some View {
        conversation
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.canvas)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VoiceDockView()
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 12)
            }
            .navigationTitle(client.connected ? (client.selected?.name ?? "轻语") : "轻语")
            .navigationSubtitle(
                client.connected
                    ? "\(client.serverName) · \(client.channels.count) 个频道 · \(client.members.count) 位成员"
                    : ""
            )
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if let channel = client.selected, client.connected,
                        channel.id != client.currentChannel
                    {
                        Button("加入频道", systemImage: "arrow.right.circle") { join(channel) }
                            .help("加入选中的频道")
                    }
                    Button {
                        if client.busy { client.disconnect() } else { client.showConnection = true }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: client.busy ? "xmark.circle" : "network")
                            Text(client.busy ? "断开" : "连接")
                        }
                        .padding(.horizontal, 12)
                    }
                    .help(client.busy ? "断开连接" : "连接服务器 ⌘K")
                }
                #if compiler(>=6.2)
                    if #available(macOS 26.0, *) {
                        ToolbarSpacer(.fixed)
                    }
                #endif
                ToolbarItem(placement: .primaryAction) {
                    Button("语音设置", systemImage: "slider.horizontal.3") {
                        client.showSettings = true
                    }
                    .help("语音设置 ⌘,")
                }
            }
            .alert(
                "频道密码",
                isPresented: Binding(
                    get: { lockedChannel != nil },
                    set: {
                        if !$0 {
                            lockedChannel = nil
                            channelPassword = ""
                        }
                    })
            ) {
                SecureField("请输入频道密码", text: $channelPassword)
                Button("加入") {
                    if let target = lockedChannel {
                        client.join(channel: target.id, password: channelPassword)
                    }
                    lockedChannel = nil
                    channelPassword = ""
                }
                Button("取消", role: .cancel) {
                    lockedChannel = nil
                    channelPassword = ""
                }
            } message: {
                Text("加入 \(lockedChannel?.name ?? "")")
            }
            .alert(
                "戳一下 \(pokeTarget?.name ?? "")",
                isPresented: Binding(
                    get: { pokeTarget != nil },
                    set: {
                        if !$0 {
                            pokeTarget = nil
                            pokeDraft = ""
                        }
                    })
            ) {
                TextField("附言（可选）", text: $pokeDraft)
                Button("发送") {
                    if let target = pokeTarget {
                        client.sendPoke(
                            to: target.id,
                            text: pokeDraft.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    pokeTarget = nil
                    pokeDraft = ""
                }
                Button("取消", role: .cancel) {
                    pokeTarget = nil
                    pokeDraft = ""
                }
            }
    }

    private func join(_ channel: Channel) {
        if channel.id == client.currentChannel { return }
        if channel.locked { lockedChannel = channel } else { client.join(channel: channel.id) }
    }

    @ViewBuilder private var conversation: some View {
        if client.connected, let channel = client.selected {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(channel.name)
                        .font(.title2.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let topic = channel.topic, !topic.isEmpty {
                        Text(topic)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, client.visibleMembers.isEmpty ? 12 : 10)

                if !client.visibleMembers.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(client.visibleMembers) { member in
                                MemberPill(
                                    member: member,
                                    isOwn: member.id == client.ownID,
                                    speaking: client.speaking.contains(member.id)
                                        || member.id == client.ownID && client.transmitting,
                                    volume: client.memberVolume(for: member),
                                    onVolumeChange: { client.setMemberVolume($0, for: member) },
                                    onToggleMute: { client.toggleMemberLocalMute(member) },
                                    onPrivateChat: { client.startPrivateChat(with: member) },
                                    onPoke: {
                                        pokeDraft = ""
                                        pokeTarget = member
                                    }
                                )
                            }
                        }
                        .padding(.horizontal, 22)
                        .padding(.bottom, 14)
                    }
                }
                Divider().padding(.horizontal, 22)
                ChatPane(draft: $chatDraft)
            }
        } else {
            VStack(spacing: 16) {
                Image(nsImage: QuietSpeakIcon.homepage)
                    .renderingMode(.template)
                    .frame(width: 56, height: 56)
                    .foregroundStyle(Palette.brand)
                    .accessibilityHidden(true)
                Text("轻语")
                    .font(.title2.weight(.semibold))
                if client.busy {
                    Text(client.statusDetail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                    ProgressView().controlSize(.small)
                } else {
                    Text("选择一个收藏服务器，或新建连接开始语音交流")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("连接服务器…") { client.showConnection = true }
                        .glassActionButton(prominent: true)
                        .controlSize(.large)
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct VoiceDockView: View {
    @EnvironmentObject private var client: ClientModel
    @Namespace private var voiceGlassNamespace

    var body: some View {
        GlassDockContainer(spacing: 10) {
            VStack(spacing: 8) {
                if let warning = client.audioWarning {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(warning)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Button {
                            withAnimation(.snappy(duration: 0.2)) { client.audioWarning = nil }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭提示")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .warningGlassSurface()
                    .morphingGlassID("audioWarning", in: voiceGlassNamespace)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                if let poke = client.latestPoke {
                    HStack(spacing: 8) {
                        Image(systemName: "hand.tap.fill")
                            .foregroundStyle(Palette.brand)
                        Text("\(poke.sender)：\(poke.text)")
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        if poke.clientID != 0 {
                            Button("回复") {
                                client.startPrivateChat(id: poke.clientID, name: poke.sender)
                                client.dismissPoke()
                            }
                            .buttonStyle(.plain)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Palette.brand)
                        }
                        Button {
                            withAnimation(.snappy(duration: 0.2)) { client.dismissPoke() }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .warningGlassSurface()
                    .morphingGlassID("pokeBanner", in: voiceGlassNamespace)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                // Keep the Liquid Glass capsules compact and centered so sidebar
                // open/close animations translate rather than reallocating glass surfaces.
                HStack(spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.system(size: 22))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(
                                client.transmitting ? Palette.speaking : Color.secondary)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(
                                client.members.first(where: { $0.id == client.ownID })?.name
                                    ?? client.selectedServer?.nickname ?? "你"
                            )
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            if let channel = client.joined {
                                Text(channel.name)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(minWidth: 68, maxWidth: 130, alignment: .leading)

                        Divider().frame(height: 24)

                        voiceToggleButton(
                            client.microphoneEnabled ? "mic.fill" : "mic.slash.fill",
                            label: client.microphoneEnabled ? "关闭麦克风" : "开启麦克风",
                            active: client.microphoneEnabled,
                            activeColor: Palette.brand
                        ) { client.toggleMicrophone() }

                        voiceToggleButton(
                            client.deafened ? "speaker.slash.fill" : "headphones",
                            label: client.deafened ? "恢复耳机" : "耳机静音",
                            active: client.deafened,
                            activeColor: .orange
                        ) { client.toggleDeafen() }

                        Spacer(minLength: 24)

                        Picker("说话方式", selection: $client.talkMode) {
                            ForEach(TalkMode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 102)
                        .disabled(!client.connected)
                        .onChange(of: client.talkMode) {
                            client.persistTalkMode()
                        }
                    }
                    .padding(.horizontal, 18)
                    .frame(minWidth: 360, idealWidth: 480, maxWidth: 540)
                    .frame(height: 50)
                    .voiceDockSurface()

                    if client.talkMode == .pushToTalk {
                        HoldToTalk(
                            enabled: client.connected && client.microphoneEnabled
                                && !client.deafened,
                            active: client.transmitting,
                            shortcutBadge: client.pttShortcut.badge,
                            onHold: { client.setHolding($0) }
                        )
                        .morphingGlassID("voiceActionPill", in: voiceGlassNamespace)
                        .help("按住说话 (\(client.pttShortcut.displayName))")
                    } else {
                        let statusIcon: String =
                            if client.transmitting {
                                "waveform"
                            } else if client.talkMode == .voiceActivity
                                && client.microphoneRequested
                            {
                                "mic.fill"
                            } else {
                                "mic.slash"
                            }
                        let statusText: String =
                            if !client.microphoneRequested {
                                "麦克风已关闭"
                            } else if !client.canSendAudio {
                                "等待话语权限"
                            } else if client.transmitting {
                                "正在说话"
                            } else {
                                "自动感应"
                            }
                        HStack(spacing: 6) {
                            Image(systemName: statusIcon)
                                .symbolEffect(
                                    .variableColor.iterative, isActive: client.transmitting)
                            Text(statusText)
                                .lineLimit(1)
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(client.transmitting ? Palette.speaking : Color.secondary)
                        .padding(.horizontal, 14)
                        .frame(minWidth: 112)
                        .frame(height: 50)
                        .interactiveGlassCapsule(
                            tint: client.transmitting ? Palette.speaking.opacity(0.28) : nil,
                            interactive: false
                        )
                        .morphingGlassID("voiceActionPill", in: voiceGlassNamespace)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.smooth(duration: 0.22), value: client.audioWarning != nil)
        .animation(.smooth(duration: 0.22), value: client.latestPoke?.id)
        .animation(.smooth(duration: 0.22), value: client.talkMode)
        .animation(.smooth(duration: 0.16), value: client.transmitting)
    }

    private func voiceToggleButton(
        _ icon: String, label: String, active: Bool, activeColor: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(active ? activeColor : Color.secondary)
                .frame(width: 34, height: 34)
                .background(
                    active ? activeColor.opacity(0.14) : Color.primary.opacity(0.001),
                    in: Circle()
                )
        }
        .buttonStyle(.plain)
        .disabled(!client.connected)
        .help(label)
        .accessibilityLabel(label)
    }
}

struct MemberPill: View {
    let member: Member
    let isOwn: Bool
    let speaking: Bool
    let volume: Double
    let onVolumeChange: (Double) -> Void
    let onToggleMute: () -> Void
    let onPrivateChat: () -> Void
    let onPoke: () -> Void
    @State private var showVolume = false
    @State private var hovered = false

    private var localMuted: Bool { !isOwn && volume <= 0.001 }
    private var hasCustomVolume: Bool { !isOwn && !localMuted && abs(volume - 1.0) >= 0.01 }

    var body: some View {
        let pill = HStack(spacing: 6) {
            Circle()
                .fill(speaking && !localMuted ? Palette.speaking : Color.secondary.opacity(0.35))
                .frame(width: 6, height: 6)
            Text(member.name + (isOwn ? "（你）" : "")).lineLimit(1)
            if localMuted {
                Image(systemName: "speaker.slash.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            } else if member.deafened {
                Image(systemName: "speaker.slash.fill").font(.caption2)
            } else if member.muted {
                Image(systemName: "mic.slash.fill").font(.caption2)
            }
            if hasCustomVolume {
                Text("\(Int((volume * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .foregroundStyle(speaking && !localMuted ? .primary : .secondary)
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(
            localMuted
                ? Color.orange.opacity(hovered ? 0.16 : 0.11)
                : (speaking
                    ? Palette.speaking.opacity(hovered ? 0.2 : 0.14)
                    : Color.primary.opacity(hovered ? 0.08 : 0.045)),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                localMuted
                    ? Color.orange.opacity(0.35)
                    : (speaking ? Palette.speaking.opacity(0.35) : Color.clear),
                lineWidth: 0.75)
        )
        .accessibilityLabel(
            "\(member.name)\(isOwn ? "，你" : "")\(localMuted ? "，已静音" : "")\(speaking ? "，正在说话" : "")"
        )

        if isOwn {
            pill
        } else {
            pill
                .contentShape(Capsule())
                .onHover { hovered = $0 }
                .onTapGesture { showVolume = true }
                .popover(isPresented: $showVolume, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(member.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Spacer()
                            Text(localMuted ? "静音" : "\(Int((volume * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(localMuted ? .orange : .secondary)
                        }
                        HStack(spacing: 8) {
                            Button {
                                onToggleMute()
                            } label: {
                                Image(
                                    systemName: localMuted
                                        ? "speaker.slash.fill" : "speaker.wave.2.fill"
                                )
                                .font(.caption)
                                .foregroundStyle(localMuted ? .orange : .secondary)
                                .frame(width: 18)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(localMuted ? "取消静音" : "静音")

                            Slider(
                                value: Binding(get: { volume }, set: { onVolumeChange($0) }),
                                in: 0...2.0
                            )
                            .labelsHidden()
                        }
                        HStack(spacing: 8) {
                            Button(localMuted ? "取消静音" : "静音") {
                                onToggleMute()
                            }
                            .controlSize(.small)
                            .tint(.primary)
                            Spacer()
                            Button("重置") {
                                onVolumeChange(1.0)
                            }
                            .controlSize(.small)
                            .tint(.primary)
                            .disabled(abs(volume - 1.0) < 0.01)
                        }
                        Divider()
                        HStack(spacing: 8) {
                            Button("私信") {
                                showVolume = false
                                onPrivateChat()
                            }
                            .controlSize(.small)
                            .tint(.primary)
                            Spacer()
                            Button("戳一下") {
                                showVolume = false
                                onPoke()
                            }
                            .controlSize(.small)
                            .tint(.primary)
                        }
                    }
                    .padding(14)
                    .frame(width: 216)
                }
                .contextMenu {
                    Button("私信") {
                        onPrivateChat()
                    }
                    Button("戳一下…") {
                        onPoke()
                    }
                    Divider()
                    Button(localMuted ? "取消静音" : "静音") {
                        onToggleMute()
                    }
                    Button("重置音量") {
                        onVolumeChange(1.0)
                    }
                    .disabled(abs(volume - 1.0) < 0.01)
                }
        }
    }
}

struct ChatPane: View {
    @EnvironmentObject var client: ClientModel
    @Binding var draft: String
    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if client.visibleMessages.isEmpty {
                            ContentUnavailableView {
                                Label("还没有消息", systemImage: "bubble.left.and.bubble.right")
                            } description: {
                                Text(client.canChat ? "发送第一条频道消息" : "加入此频道后即可发送消息")
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 56)
                        }
                        ForEach(client.visibleMessages) { message in
                            HStack(alignment: .top, spacing: 10) {
                                if message.scope == "system" {
                                    Image(systemName: "info.circle")
                                        .font(.title3)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 28, height: 28)
                                } else {
                                    Text(String(message.sender.prefix(1)))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 28, height: 28)
                                        .background(Palette.selection, in: Circle())
                                        .accessibilityHidden(true)
                                }
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 8) {
                                        Text(message.sender)
                                            .font(.subheadline.weight(.semibold))
                                        if message.scope == "server" || message.scope == "private"
                                            || message.scope == "poke"
                                        {
                                            let badgeText: String =
                                                switch message.scope {
                                                case "server": "服务器"
                                                case "poke": "戳一下"
                                                default:
                                                    if message.outgoing,
                                                        let recipient = message.recipient
                                                    {
                                                        "私信 → \(recipient)"
                                                    } else {
                                                        "私信"
                                                    }
                                                }
                                            if message.scope == "private", !message.outgoing,
                                                let cid = message.clientID
                                            {
                                                Button(badgeText) {
                                                    client.startPrivateChat(
                                                        id: cid, name: message.sender)
                                                }
                                                .buttonStyle(.plain)
                                                .font(.caption2)
                                                .foregroundStyle(Palette.brand)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(
                                                    Palette.accent.opacity(0.14), in: Capsule())
                                            } else {
                                                Text(badgeText)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 1)
                                                    .background(
                                                        .quaternary.opacity(0.6), in: Capsule())
                                            }
                                        }
                                        Text(message.time, style: .time)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text(message.text)
                                        .font(.body)
                                        .foregroundStyle(
                                            message.scope == "system" ? .secondary : .primary
                                        )
                                        .textSelection(.enabled)
                                        .lineSpacing(3)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .id(message.id)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(22)
                }
                .softBottomScrollEdge()
                .onChange(of: client.messages.last?.id) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
                .onChange(of: client.selectedChannel) {
                    draft = ""
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            if let targetName = client.privateTargetName, client.privateTargetID != nil {
                HStack(spacing: 6) {
                    Text("私信 · \(targetName)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Palette.brand)
                        .lineLimit(1)
                    Button {
                        client.clearPrivateChat()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切回频道聊天")
                    Spacer()
                }
                .padding(.horizontal, 26)
                .padding(.bottom, 6)
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField(
                    client.privateTargetName.map { "发私信给 \($0)…" }
                        ?? (client.canChat ? "发送消息…" : "加入频道后发送消息"),
                    text: $draft, axis: .vertical
                )
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .font(.body)
                .padding(.vertical, 4)
                .disabled(!client.canChat)
                .onSubmit(send)
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(
                            canSend ? Palette.accent : Color.secondary.opacity(0.3), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel("发送消息")
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .background(
                Palette.input, in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.16), lineWidth: 0.75)
            )
            .padding(.horizontal, 22)
            .padding(.bottom, draft.utf8.count > 1024 ? 6 : 10)
            if draft.utf8.count > 1024 {
                Text("消息超过 1024 字节")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 26)
                    .padding(.bottom, 6)
            }
        }
    }

    private var canSend: Bool {
        client.canChat
            && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draft.utf8.count <= 1024
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 1024, client.canChat else { return }
        client.sendChat(text)
        draft = ""
    }
}

// Non-blocking mouse-down/drag/up hold control sharing the exact same active visual state as PTT key.
struct HoldToTalk: View {
    let enabled: Bool
    let active: Bool
    let shortcutBadge: String
    let onHold: (Bool) -> Void

    var body: some View {
        ZStack {
            HStack(spacing: 6) {
                Image(systemName: active ? "waveform" : "mic.fill")
                    .symbolEffect(.variableColor.iterative, isActive: active)
                Text(active ? "正在说话…" : "按住说话  \(shortcutBadge)")
                    .lineLimit(1)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(
                active
                    ? Palette.speaking
                    : (enabled ? Color.primary : Color.secondary.opacity(0.6))
            )
        }
        .padding(.horizontal, 14)
        .frame(minWidth: 112)
        .frame(height: 50)
        .interactiveGlassCapsule(
            tint: active ? Palette.speaking.opacity(0.32) : nil,
            interactive: false
        )
        .scaleEffect(active && enabled ? 0.97 : 1.0)
        .opacity(enabled ? 1.0 : 0.65)
        .animation(.smooth(duration: 0.16), value: active)
        .overlay {
            HoldMouseOverlay(enabled: enabled, onHold: onHold)
        }
        .onChange(of: enabled) { _, isEnabled in
            if !isEnabled { onHold(false) }
        }
        .onDisappear { onHold(false) }
        .accessibilityElement()
        .accessibilityLabel(active ? "正在说话" : "按住说话")
        .accessibilityAddTraits(.isButton)
    }
}

private struct HoldMouseOverlay: NSViewRepresentable {
    let enabled: Bool
    let onHold: (Bool) -> Void

    func makeNSView(context: Context) -> HoldTrackingView {
        let view = HoldTrackingView()
        view.isHoldEnabled = enabled
        view.onHold = onHold
        return view
    }

    func updateNSView(_ view: HoldTrackingView, context: Context) {
        view.isHoldEnabled = enabled
        view.onHold = onHold
    }

    @MainActor final class HoldTrackingView: NSView {
        var isHoldEnabled = false
        var onHold: ((Bool) -> Void)?
        private var tracking = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard isHoldEnabled else { return }
            tracking = true
            onHold?(true)
        }

        override func mouseDragged(with event: NSEvent) {
            guard tracking else { return }
            guard isHoldEnabled else {
                tracking = false
                onHold?(false)
                return
            }
            let inside = bounds.contains(convert(event.locationInWindow, from: nil))
            onHold?(inside)
        }

        override func mouseUp(with event: NSEvent) {
            guard tracking else { return }
            tracking = false
            onHold?(false)
        }
    }
}
