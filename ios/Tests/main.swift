import Foundation

// 純正リモコンの記録 (samples.json) と、tinytuya が作る通信データに一致するか照合する。
// 引数に --live を付けると、devices.json の鍵で本物のリモコン本体を探して接続を確かめる (赤外線は出さない)

let root = URL(fileURLWithPath: CommandLine.arguments[1])
func check(_ ok: Bool, _ what: String) { if !ok { print("NG:", what); exit(1) } }
func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

if CommandLine.arguments.contains("--live") {
    struct Entry: Decodable { let id: String, key: String, category: String }
    let all = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: root.appendingPathComponent("devices.json")))
    let e = all.first { $0.category == "wnykq" }!
    let device = TuyaDevice(id: e.id, key: e.key)
    check(device.isValid, "devices.json の値")
    let start = Date()
    let host = try await device.search()
    print(String(format: "発見 %.1f秒", Date().timeIntervalSince(start)))
    let ok = try await device.answers(at: host)
    check(ok, "接続")
    let wrong = (try? await TuyaDevice(id: e.id, key: "0123456789abcdef").answers(at: host)) ?? false
    check(!wrong, "違う鍵を見分けられない")
    print("本物のリモコン本体と接続OK / 違う鍵は拒否")
    exit(0)
}

func st(_ f: (inout ACState) -> Void = { _ in }) -> ACState { var s = ACState(); s.power = true; s.heat = 22.5; f(&s); return s }
let expected: [String: [(ACState, UInt8)]] = [
    "heat": [(st { $0.heat = 22 }, 6)], "temp": [(st(), 2)],
    "fan": [Fan.quiet, .one, .two, .three, .four, .powerful, .auto].map { f in (st { $0.fan = f }, 0x11) },
    "vertical": [true, false].map { x in (st { $0.v = x }, 7) },
    "horizontal": [true, false].map { x in (st { $0.h = x }, 8) },
    "auto": [(st { $0.mode = .auto }, 0x17)], "auto_temp": [1, 2].map { n in (st { $0.mode = .auto; $0.auto = n }, 2) },
    "dry": [(st { $0.mode = .dry; $0.dry = -1 }, 0)], "dry_temp": [0, 1].map { n in (st { $0.mode = .dry; $0.dry = n }, 2) },
    "blow": [(st { $0.mode = .blow }, 0)], "cool": [(st { $0.mode = .cool; $0.fan = .quiet }, 6)],
    "heat_end": [(st(), 6)], "stop": [(st { $0.power = false }, 1)],
]
struct Record: Decodable { let hex: String }
let samples = try JSONDecoder().decode([String: [Record]].self, from: Data(contentsOf: root.appendingPathComponent("samples.json")))
check(Set(samples.keys) == Set(expected.keys), "記録の種類")
var n = 0
for (name, items) in expected {
    check(items.count == samples[name]!.count, name)
    for ((s, button), r) in zip(items, samples[name]!) {
        let h = r.hex.filter(\.isHexDigit)
        let want = stride(from: 0, to: h.count, by: 2).map { i -> UInt8 in
            let a = h.index(h.startIndex, offsetBy: i); return UInt8(h[a..<h.index(a, offsetBy: 2)], radix: 16)!
        }
        check(s.signal(button: button, clock: (want[10], want[11])) == want, "信号 \(name)")
        n += 1
    }
}

// 操作とボタン種別
let up = try st().applying(.up)
check(up.state.heat == 23 && up.button == 2, "温度を上げる")
check((try? st { $0.heat = 30 }.applying(.up)) == nil, "上限")
check((try? st { $0.mode = .auto; $0.auto = -2 }.applying(.down)) == nil, "補正の下限")
check((try? ACState().applying(.up)) == nil, "停止中の操作")
check((try? st { $0.mode = .dry }.applying(.fan(.one))) == nil, "除湿の風量")
let cool = try ACState().applying(.mode(.cool))
check(cool.state.power && cool.button == 6, "冷房")

// 設定の共有
let swing = try st { $0.v = true }.applying(.vertical, seen: st())
check(swing.state.v, "スイングは見えていた設定の逆")
var mine = SavedState(state: st(), at: 5000, by: "mac")
check(mine.record == nil, "共有済みなら送らない")
mine.operated(cool.state, sharing: true, now: 100)
check(mine.at == 5001 && mine.by == "iphone" && mine.record?.state.mode == .cool, "時計が遅れていても、あとの操作が新しい")
check(mine.adopting(nil) == mine, "共有先が空なら手元のまま")
let wire = #"{"state":{"power":true,"mode":"heat","heat":23,"cool":26.5,"auto":0,"dry":-1,"fan":"1","v":false,"h":true},"at":6000,"by":"mac"}"#
let theirs = mine.adopting(try JSONDecoder().decode(SharedRecord?.self, from: Data(wire.utf8)))
check(theirs.state.heat == 23 && theirs.state.fan == .one && theirs.by == "mac" && !theirs.unsynced, "相手の設定に合わせる")
check(theirs.origin()?.hasPrefix("Macから 1/1 ") == true || theirs.origin()?.hasPrefix("Macから 12/31 ") == true, "操作した機器と時刻")

// 室温と湿度
let mac = "AA:BB:CC:DD:EE:FF", now = Date()
func advert(_ low: UInt8, _ high: UInt8, _ humidity: UInt8) -> Data {
    Data([0x69, 0x09, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF, 0, 0, low, high, humidity])
}
var room = Reading(advert(0x05, 0x80 | 24, 0x80 | 45), meter: mac)!
check(room.temp == 24.5 && room.humidity == 45, "室温と湿度")
check(Reading(advert(3, 2, 45), meter: "")?.temp == -2.3, "氷点下")
check(Reading(advert(5, 0x98, 45), meter: "AA:BB:CC:DD:EE:00") == nil, "別の温湿度計")
check(Reading(advert(5, 0x98, 45).prefix(12), meter: mac) == nil && Reading(advert(5, 0x98, 101), meter: mac) == nil, "おかしな値")
room.at = now - 3000
check(room.isUsable(openedAt: now, now: now + 900) && !room.isUsable(openedAt: now, now: now + 901), "開いてから15分")
check(!room.isUsable(openedAt: now + 700, now: now + 700), "1時間より前の値")
room.at = now + 600
check(room.isUsable(openedAt: now, now: now + 1500) && !room.isUsable(openedAt: now, now: now + 1501), "読めてから15分")
let qr = "aircon://setup?id=abcdefghij0123456789zz&key=0123456789abcdef&host="
check(SetupLink(URL(string: qr + "&meter=AA%3ABB%3ACC%3ADD%3AEE%3AFF")!)?.meter == mac, "QRコードの温湿度計")
check(SetupLink(URL(string: qr)!)?.meter == "" && SetupLink(URL(string: qr + "&meter=x")!)?.meter == "", "温湿度計の指定なし")

// 通信データ (ダミーの鍵)
let frames = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: root.appendingPathComponent("ios/Tests/tinytuya-frames.json")))
let device = TuyaDevice(id: "abcdefghij0123456789zz", key: "0123456789abcdef")
let control = device.controlFrame(pulses: encodePulses(st().signal(button: 2)), time: 1_700_000_000)
check(hex(control) == frames["control"], "操作の通信データ")
check(hex(device.queryFrame(time: 1_700_000_000)) == frames["query"], "接続確認の通信データ")

// 分割・連結して届いた応答
func reply(_ command: UInt8, _ body: [UInt8]) -> Data {
    let d = Data([0, 0, 0x55, 0xAA, 0, 0, 0, 1, 0, 0, 0, command, 0, 0, 0, UInt8(body.count + 12), 0, 0, 0, 0] + body)
    let c = crc32(d)
    return d + Data([24, 16, 8, 0].map { UInt8(c >> $0 & 0xFF) } + [0, 0, 0xAA, 0x55])
}
var buffer = reply(8, [1, 2]) + reply(7, []).prefix(20)
let first = try TuyaFrame.take(from: &buffer), partial = try TuyaFrame.take(from: &buffer)
check(first?.command == 8 && first?.payload == Data([1, 2]) && partial == nil, "分割された応答")
buffer += reply(7, []).suffix(8)
let ack = try TuyaFrame.take(from: &buffer)
check(ack?.command == 7 && ack?.code == 0 && buffer.isEmpty, "受理の応答")
print("\(n)個の信号と通信データがすべて一致")
