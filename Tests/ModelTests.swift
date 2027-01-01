import Foundation

@main struct ModelTests {
    static func main() throws {
        func check(_ input: String, _ expected: String) throws {
            let value = try ConnectionAddress.normalize(input)
            assert(value == expected)
        }
        try check(" example.com ", "example.com")
        try check("127.0.0.1:3918", "127.0.0.1:3918")
        try check("[::1]", "[::1]:9987")
        try check("[::1]:3918", "[::1]:3918")
        try check("::1", "[::1]:9987")
        try check("ts3server://example.com?nickname=abc", "example.com")
        try check("ts3server://example.com:3918", "example.com:3918")
        try check("ts3server://example.com?port=3918&nickname=abc", "example.com:3918")
        try check("ts3server://[::1]:3918", "[::1]:3918")
        try check("ts3server://[::1]?port=3918", "[::1]:3918")
        try check("ts3server://[::1]", "[::1]:9987")
        for bad in [
            "", "some host", "host:0", "host:65536", "host:abc", "host:+9987", "host:", ":9987",
            "[]", "[]:9987", "[example]", "ts3server://", "ts3server://?port=9987",
            "ts3server://example.com?port=0", "ts3server://example.com?port=abc",
            "https://example.com",
        ] {
            do {
                _ = try ConnectionAddress.normalize(bad)
                fatalError("Accepted invalid input: \(bad)")
            } catch {}
        }
        func channel(_ id: UInt64, _ order: UInt64, _ parent: UInt64 = 0) -> Channel {
            Channel(
                id: id, parent: parent, order: order, name: "\(id)", topic: nil, locked: false,
                codec: "OpusVoice")
        }
        let list = [channel(3, 9), channel(9, 0), channel(1, 3), channel(4, 0, 9)]
        assert(orderedChannels(list, parent: 0).map(\.id) == [9, 3, 1])
        assert(orderedChannels(list, parent: 9).map(\.id) == [4])
        assert(orderedChannels([channel(3, 9), channel(9, 3)], parent: 0).count == 2)
        let payload = Data(
            #"{"server":"测试","welcome":"欢迎","own":42,"currentChannel":9,"channels":[{"id":9,"parent":0,"order":0,"name":"大厅","topic":null,"locked":false,"codec":"OpusVoice"}],"clients":[{"id":42,"channel":9,"name":"你","muted":true,"deafened":false},{"id":43,"uid":"deadbeef","channel":9,"name":"队友","muted":false,"deafened":false}]}"#
                .utf8)
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: payload)
        assert(snapshot.channels[0].name == "大厅" && snapshot.clients[0].muted)
        assert(snapshot.clients[0].uid == nil && snapshot.clients[0].persistentKey == "name:你")
        assert(
            snapshot.clients[1].uid == "deadbeef"
                && snapshot.clients[1].persistentKey == "uid:deadbeef")

        let devicesPayload = Data(
            #"{"inputs":[{"id":"in-1","name":"内置麦克风"}],"outputs":[{"id":"out-1","name":"MacBook Pro 扬声器"}],"defaultInput":"内置麦克风","defaultOutput":"MacBook Pro 扬声器"}"#
                .utf8)
        let devices = try JSONDecoder().decode(AudioDevicesPayload.self, from: devicesPayload)
        assert(devices.inputs.count == 1 && devices.outputs[0].id == "out-1")

        let shortcut = PTTShortcut.regularKey(keyCode: 9)
        assert(shortcut.displayName == "V" && shortcut.badge == "V" && !shortcut.isModifierOnly)
        let encodedShortcut = try JSONEncoder().encode(shortcut)
        let decodedShortcut = try JSONDecoder().decode(PTTShortcut.self, from: encodedShortcut)
        assert(decodedShortcut == shortcut)
        assert(
            PTTShortcut.defaultOption.badge == "⌥" && PTTShortcut.defaultOption.isModifierOnly)

        assert(AppPreferences.clampVolume(-0.5) == 0.0)
        assert(AppPreferences.clampVolume(3.0) == 1.5)
        assert(AppPreferences.clampVolume(.nan) == 1.0)
        assert(AppPreferences.clampMemberVolume(-1.0) == 0.0)
        assert(AppPreferences.clampMemberVolume(2.5) == 2.0)
        assert(AppPreferences.clampMemberVolume(.infinity) == 1.0)
        assert(AppPreferences.clampVadThreshold(0.0) == 0.05)
        assert(AppPreferences.clampVadThreshold(1.2) == 0.95)
        assert(AppPreferences.clampVadThreshold(.nan) == 0.35)

        let link = ConnectionAddress.parseDeepLink(
            URL(
                string:
                    "ts3server://example.com?port=3918&nickname=Greenhats&password=secret&channel=Minecraft&addbookmark=MyServer"
            )!)!
        assert(link.address == "example.com:3918")
        assert(link.nickname == "Greenhats" && link.password == "secret")
        assert(link.channelName == "Minecraft" && link.name == "MyServer")
        assert(ConnectionAddress.parseDeepLink(URL(string: "https://example.com")!) == nil)

        let idSummary = IdentitySummary(uid: "test/9PZ9vww/Bpf5vJxtJhpz80=", level: 21)
        assert(idSummary.shortUID == "test/9PZ…hpz80=")

        print(
            "PASS: address validation, SRV preservation, IPv6, predecessor channel ordering, Unicode snapshot decoding, audio devices & PTT shortcut preferences"
        )
    }
}
