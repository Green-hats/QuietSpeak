import Foundation
import Security

struct ServerBookmark: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var address: String
    var nickname: String
}

// Private TS3 keys and passwords stay in the user's login Keychain.
enum SecureStore {
    private static let service = "app.quietspeak.personal"
    static func read(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }
    @discardableResult static func save(_ value: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: account,
        ]
        if value.isEmpty {
            let result = SecItemDelete(query as CFDictionary)
            return result == errSecSuccess || result == errSecItemNotFound
        }
        let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8)]
        let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var add = query
        add.merge(attributes) { _, new in new }
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

struct Channel: Identifiable, Decodable, Equatable {
    let id: UInt64
    let parent: UInt64
    let order: UInt64
    let name: String
    let topic: String?
    let locked: Bool
    let codec: String
}
struct Member: Identifiable, Decodable, Equatable {
    let id: UInt16
    let uid: String?
    let channel: UInt64
    let name: String
    let muted: Bool
    let deafened: Bool

    var persistentKey: String {
        if let uid, !uid.isEmpty { return "uid:\(uid)" }
        return "name:\(name)"
    }
}
struct AudioDeviceOption: Identifiable, Decodable, Equatable {
    let id: String
    let name: String
}
struct AudioDevicesPayload: Decodable, Equatable {
    let inputs: [AudioDeviceOption]
    let outputs: [AudioDeviceOption]
    let defaultInput: String
    let defaultOutput: String
}
enum PTTModifier: String, Codable, CaseIterable, Equatable {
    case option
    case control
    case shift
    case command

    var symbol: String {
        switch self {
        case .option: "⌥"
        case .control: "⌃"
        case .shift: "⇧"
        case .command: "⌘"
        }
    }

    var displayName: String {
        switch self {
        case .option: "⌥ Option"
        case .control: "⌃ Control"
        case .shift: "⇧ Shift"
        case .command: "⌘ Command"
        }
    }
}
struct PTTShortcut: Codable, Equatable {
    var modifier: PTTModifier?
    var keyCode: UInt16?
    var keyLabel: String?

    static let defaultOption = PTTShortcut(modifier: .option, keyCode: nil, keyLabel: nil)

    static func modifierKey(_ modifier: PTTModifier) -> PTTShortcut {
        PTTShortcut(modifier: modifier, keyCode: nil, keyLabel: nil)
    }

    static func regularKey(keyCode: UInt16, label: String? = nil) -> PTTShortcut {
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = (trimmed?.isEmpty == false) ? trimmed! : Self.label(forKeyCode: keyCode)
        return PTTShortcut(modifier: nil, keyCode: keyCode, keyLabel: resolved)
    }

    var isModifierOnly: Bool { modifier != nil && keyCode == nil }

    var displayName: String {
        if let modifier, keyCode == nil { return modifier.displayName }
        if let keyCode { return keyLabel ?? Self.label(forKeyCode: keyCode) }
        return Self.defaultOption.displayName
    }

    var badge: String {
        if let modifier, keyCode == nil { return modifier.symbol }
        if let keyCode { return keyLabel ?? Self.label(forKeyCode: keyCode) }
        return Self.defaultOption.badge
    }

    static func label(forKeyCode keyCode: UInt16) -> String {
        switch keyCode {
        case 0: "A"
        case 1: "S"
        case 2: "D"
        case 3: "F"
        case 4: "H"
        case 5: "G"
        case 6: "Z"
        case 7: "X"
        case 8: "C"
        case 9: "V"
        case 11: "B"
        case 12: "Q"
        case 13: "W"
        case 14: "E"
        case 15: "R"
        case 16: "Y"
        case 17: "T"
        case 18: "1"
        case 19: "2"
        case 20: "3"
        case 21: "4"
        case 22: "6"
        case 23: "5"
        case 24: "="
        case 25: "9"
        case 26: "7"
        case 27: "-"
        case 28: "8"
        case 29: "0"
        case 30: "]"
        case 31: "O"
        case 32: "U"
        case 33: "["
        case 34: "I"
        case 35: "P"
        case 36: "Return"
        case 37: "L"
        case 38: "J"
        case 39: "'"
        case 40: "K"
        case 41: ";"
        case 42: "\\"
        case 43: ","
        case 44: "/"
        case 45: "N"
        case 46: "M"
        case 47: "."
        case 48: "Tab"
        case 49: "Space"
        case 50: "`"
        case 51: "Delete"
        case 53: "Esc"
        case 64: "F17"
        case 79: "F18"
        case 80: "F19"
        case 90: "F20"
        case 96: "F5"
        case 97: "F6"
        case 98: "F7"
        case 99: "F3"
        case 100: "F8"
        case 101: "F9"
        case 103: "F11"
        case 105: "F13"
        case 106: "F16"
        case 107: "F14"
        case 109: "F10"
        case 111: "F12"
        case 113: "F15"
        case 118: "F4"
        case 120: "F2"
        case 122: "F1"
        case 123: "←"
        case 124: "→"
        case 125: "↓"
        case 126: "↑"
        default: "Key \(keyCode)"
        }
    }
}
enum AppPreferences {
    static let volumeKey = "settings.volume"
    static let talkModeKey = "settings.talkMode"
    static let inputDeviceKey = "settings.inputDeviceID"
    static let outputDeviceKey = "settings.outputDeviceID"
    static let pttShortcutKey = "settings.pttShortcut"
    static let globalPTTKey = "settings.globalPushToTalk"
    static let memberVolumesKey = "settings.memberVolumes"
    static let vadThresholdKey = "settings.vadThreshold"
    static let noiseSuppressionKey = "settings.noiseSuppression"
    static let soundCuesKey = "settings.soundCues"
    static let notificationsKey = "settings.notifications"

    static func clampVolume(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, 0.0), 1.5)
    }

    static func clampMemberVolume(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, 0.0), 2.0)
    }

    static func clampVadThreshold(_ value: Double) -> Double {
        guard value.isFinite else { return 0.35 }
        return min(max(value, 0.05), 0.95)
    }
}
struct ChatMessage: Identifiable {
    let id = UUID()
    let time = Date()
    let sender: String
    let text: String
    let channel: UInt64
    let scope: String
    let outgoing: Bool
    let clientID: UInt16?
    let recipient: String?

    init(
        sender: String, text: String, channel: UInt64, scope: String, outgoing: Bool,
        clientID: UInt16? = nil, recipient: String? = nil
    ) {
        self.sender = sender
        self.text = text
        self.channel = channel
        self.scope = scope
        self.outgoing = outgoing
        self.clientID = clientID
        self.recipient = recipient
    }
}
struct PokeNotice: Identifiable, Equatable {
    let id = UUID()
    let sender: String
    let clientID: UInt16
    let text: String
}
struct IdentitySummary: Equatable {
    let uid: String
    let level: Int

    var shortUID: String {
        guard uid.count > 16 else { return uid }
        return "\(uid.prefix(8))…\(uid.suffix(6))"
    }
}
struct DeepLinkRequest: Equatable {
    let name: String
    let address: String
    let nickname: String
    let password: String
    let channelName: String?
    let channelID: UInt64?
    let channelPassword: String?
}
struct Snapshot: Decodable {
    let server: String
    let welcome: String
    let own: UInt16
    let currentChannel: UInt64
    let channels: [Channel]
    let clients: [Member]
}

// TeamSpeak channel order stores a predecessor, rather than a numeric rank.
func orderedChannels(_ channels: [Channel], parent: UInt64) -> [Channel] {
    var pending = channels.filter { $0.parent == parent }.sorted { $0.id < $1.id }
    var result: [Channel] = []
    var previous: UInt64 = 0
    while !pending.isEmpty {
        let index = pending.firstIndex { $0.order == previous } ?? 0
        let channel = pending.remove(at: index)
        result.append(channel)
        previous = channel.id
    }
    return result
}

struct ConnectionAddress {
    private static func parsePort(_ raw: Substring) throws -> Int {
        guard !raw.isEmpty, raw.allSatisfy({ $0.isASCII && $0.isNumber }),
            let port = Int(raw), (1...65535).contains(port)
        else { throw InputError("端口需要在 1–65535 之间") }
        return port
    }

    static func normalize(_ raw: String) throws -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw InputError("请输入服务器地址") }
        guard !text.contains(where: { $0.isWhitespace }) else { throw InputError("服务器地址不能包含空格") }
        if text.lowercased().hasPrefix("ts3server://") {
            guard let url = URLComponents(string: text), let rawHost = url.host, !rawHost.isEmpty
            else {
                throw InputError("无效的 TS3 连接地址")
            }
            let host =
                rawHost.hasPrefix("[") && rawHost.hasSuffix("]")
                ? String(rawHost.dropFirst().dropLast()) : rawHost
            guard !host.isEmpty else { throw InputError("无效的 TS3 连接地址") }
            var explicitPort = url.port
            if explicitPort == nil,
                let queryPort = url.queryItems?.first(where: { $0.name.lowercased() == "port" })?
                    .value
            {
                explicitPort = try parsePort(Substring(queryPort))
            }
            if let explicitPort {
                guard (1...65535).contains(explicitPort) else {
                    throw InputError("端口需要在 1–65535 之间")
                }
                return host.contains(":") ? "[\(host)]:\(explicitPort)" : "\(host):\(explicitPort)"
            }
            return host.contains(":") ? "[\(host)]:9987" : host
        }
        guard !text.contains("/"), !text.contains("?"), !text.contains("#") else {
            throw InputError("请输入域名或 IP，可附带 :端口")
        }
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]"),
                close > text.index(after: text.startIndex)
            else {
                throw InputError("IPv6 地址格式不正确")
            }
            let host = text[text.index(after: text.startIndex)..<close]
            guard host.contains(":") else { throw InputError("IPv6 地址格式不正确") }
            let suffix = text[text.index(after: close)...]
            if suffix.isEmpty { return "[\(host)]:9987" }
            guard suffix.hasPrefix(":") else { throw InputError("端口需要在 1–65535 之间") }
            let port = try parsePort(suffix.dropFirst())
            return "[\(host)]:\(port)"
        }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2 {
            guard !parts[0].isEmpty else { throw InputError("端口需要在 1–65535 之间") }
            let port = try parsePort(parts[1])
            return "\(parts[0]):\(port)"
        }
        if parts.count > 2 { return "[\(text)]:9987" }
        return text
    }

    static func parseDeepLink(_ url: URL) -> DeepLinkRequest? {
        guard url.scheme?.lowercased() == "ts3server",
            let address = try? normalize(url.absoluteString),
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        func query(_ name: String) -> String? {
            components.queryItems?.first(where: { $0.name.lowercased() == name })?.value
        }
        let nickname = query("nickname")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let password = query("password") ?? ""
        let bookmarkName =
            query("addbookmark")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let channelName = query("channel")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let channelID = query("cid").flatMap { UInt64($0) }
        let channelPassword = query("channelpassword")
        return DeepLinkRequest(
            name: bookmarkName,
            address: address,
            nickname: nickname,
            password: password,
            channelName: channelName?.isEmpty == false ? channelName : nil,
            channelID: channelID,
            channelPassword: channelPassword?.isEmpty == false ? channelPassword : nil
        )
    }
}
struct InputError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
