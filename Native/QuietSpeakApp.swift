import AppKit
import SwiftUI

@main struct QuietSpeakApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var client = ClientModel()

    var body: some Scene {
        Window("轻语", id: "main") {
            MainView()
                .environmentObject(client)
                .frame(minWidth: 760, minHeight: 620)
                .tint(Palette.accent)
                .onAppear { delegate.attach(client) }
                .onOpenURL { client.handleIncomingURL($0) }
        }
        .defaultSize(width: 1120, height: 730)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            QuietSpeakCommands(client: client)
        }

        MenuBarExtra {
            MenuBarMenuView(client: client)
        } label: {
            MenuBarIconView(client: client)
        }
    }
}

extension Notification.Name {
    static let quietSpeakToggleChannels = Notification.Name("app.quietspeak.toggleChannels")
}

private struct QuietSpeakCommands: Commands {
    @ObservedObject var client: ClientModel
    @AppStorage("nativeSplitColumnState") private var storedVisibility = "all"

    private var channelVisible: Binding<Bool> {
        Binding(
            get: { storedVisibility != "detailOnly" },
            set: { _ in
                NotificationCenter.default.post(name: .quietSpeakToggleChannels, object: nil)
            }
        )
    }

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Toggle("显示频道列表", isOn: channelVisible)
                .keyboardShortcut("2", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .newItem) {
            Button("连接服务器…") { client.showConnection = true }.keyboardShortcut("k")
        }
        CommandMenu("语音") {
            Button(client.microphoneEnabled ? "关闭麦克风" : "开启麦克风") { client.toggleMicrophone() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!client.connected)
            Button(client.deafened ? "恢复耳机" : "耳机静音") { client.toggleDeafen() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!client.connected)
            Divider()
            Button("断开连接") { client.disconnect() }.disabled(!client.busy)
        }
        CommandGroup(replacing: .appSettings) {
            Button("语音设置…") { client.showSettings = true }.keyboardShortcut(",")
        }
    }
}

private struct MenuBarMenuView: View {
    @ObservedObject var client: ClientModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(
            client.connected
                ? (client.joined.map { "\(client.serverName) · \($0.name)" } ?? client.serverName)
                : "轻语 · 未连接")
        Divider()
        Button(client.microphoneEnabled ? "关闭麦克风" : "开启麦克风") { client.toggleMicrophone() }
            .disabled(!client.connected)
        Button(client.deafened ? "恢复耳机" : "耳机静音") { client.toggleDeafen() }
            .disabled(!client.connected)
        Picker(
            "说话方式",
            selection: Binding(
                get: { client.talkMode },
                set: {
                    client.talkMode = $0
                    client.persistTalkMode()
                }
            )
        ) {
            ForEach(TalkMode.allCases) { Text($0.rawValue).tag($0) }
        }
        Divider()
        Button("显示轻语") {
            bringMainWindowToFront()
        }
        Button("语音设置…") {
            bringMainWindowToFront()
            client.showSettings = true
        }
        Button("断开连接") { client.disconnect() }.disabled(!client.busy)
        Divider()
        Button("退出轻语") { NSApp.terminate(nil) }
    }

    private func bringMainWindowToFront() {
        NSApp.activate()
        if let window = NSApp.windows.first(where: {
            $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized)
        }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
    }
}

private struct MenuBarIconView: View {
    @ObservedObject var client: ClientModel

    var body: some View {
        let icon = QuietSpeakIcon.menuBar(
            speaking: client.transmitting,
            deafened: client.deafened,
            micEnabled: client.connected && client.microphoneEnabled
        )
        Image(nsImage: icon)
            .renderingMode(.template)
            .accessibilityLabel(
                client.deafened
                    ? "轻语，耳机静音"
                    : (client.transmitting ? "轻语，正在说话" : "轻语")
            )
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var client: ClientModel?
    private var queuedURLs: [URL] = []

    func attach(_ client: ClientModel) {
        self.client = client
        if !queuedURLs.isEmpty {
            let pending = queuedURLs
            queuedURLs.removeAll()
            for url in pending {
                client.handleIncomingURL(url)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let client {
                client.handleIncomingURL(url)
            } else {
                queuedURLs.append(url)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { client?.shutdown() }
}

enum Palette {
    static let accent = Color(red: 0.16, green: 0.47, blue: 0.37)
    static let speaking = Color(nsColor: .systemGreen)
    static let canvas = Color(nsColor: .textBackgroundColor)
    static let input = Color(nsColor: .controlBackgroundColor)
    static let selection = Color.primary.opacity(0.06)
    static let brand = Color(
        nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
                return NSColor(srgbRed: 0.48, green: 0.75, blue: 0.63, alpha: 1)
            }
            return NSColor(srgbRed: 0.16, green: 0.47, blue: 0.37, alpha: 1)
        })
}
