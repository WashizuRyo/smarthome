import Foundation

// ハイセンス HA-S25D-W の設定と赤外線信号。ac.py の build / encode / apply と同じ規則 (形式は README を参照)

enum Mode: String, Codable, CaseIterable {
    case heat, cool, auto, dry, blow
    var name: String { ["heat": "暖房", "cool": "冷房", "auto": "自動", "dry": "除湿", "blow": "送風"][rawValue]! }
    var code: UInt8 { [.heat: 0, .auto: 1, .cool: 2, .dry: 3, .blow: 4][self]! }
    /// 運転を切り替えたときに「押したボタン」として送る値
    var button: UInt8 { [.heat: 0x06, .cool: 0x06, .auto: 0x17, .dry: 0x00, .blow: 0x00][self]! }
}

enum Fan: String, Codable, CaseIterable {
    case auto, quiet, one = "1", two = "2", three = "3", four = "4", powerful
    var name: String { ["auto": "自動", "quiet": "しずか", "powerful": "パワフル"][rawValue] ?? rawValue }
    var code: UInt8 { [.auto: 0x7F, .quiet: 1, .one: 10, .two: 45, .three: 65, .four: 90, .powerful: 100][self]! }
}

enum Command {
    case mode(Mode), on, off, up, down, fan(Fan), vertical, horizontal
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct ACState: Codable, Equatable {
    var power = false, mode = Mode.heat, fan = Fan.auto, v = false, h = false
    var heat = 22.0, cool = 26.0, auto = 0, dry = 0

    func allows(_ f: Fan) -> Bool {
        switch mode {
        case .dry: return false                          // 除湿は風量変更不可
        case .blow: return f != .auto && f != .powerful  // 送風は自動・パワフル不可
        default: return true
        }
    }
    var realFan: Fan {
        if mode == .dry { return .auto }
        return allows(fan) ? fan : .quiet
    }
    var tempText: String {
        switch mode {
        case .heat: return String(format: "%.1f°", heat)
        case .cool: return String(format: "%.1f°", cool)
        case .auto: return auto == 0 ? "±0" : String(format: "%+d", auto)
        case .dry: return dry == 0 ? "±0" : String(format: "%+d", dry)
        case .blow: return "—"
        }
    }

    /// 操作を反映した新しい設定と、送信するボタン種別を返す。
    /// スイングは、操作した人に見えていた設定 (seen) の逆にする
    func applying(_ c: Command, seen: ACState? = nil) throws -> (state: ACState, button: UInt8) {
        var s = self
        switch c {
        case .mode(let m): s.mode = m; s.power = true; return (s, m.button)
        case .on: s.power = true; return (s, mode.button)
        case .off: s.power = false; return (s, 0x01)
        default: break
        }
        guard power else { throw Failure("停止中です。先に運転してください") }
        switch c {
        case .fan(let f):
            guard allows(f) else { throw Failure("\(mode.name)では、その風量にできません") }
            s.fan = f; return (s, 0x11)
        case .vertical: s.v = !(seen ?? self).v; return (s, 0x07)
        case .horizontal: s.h = !(seen ?? self).h; return (s, 0x08)
        case .up: try s.step(1)
        default: try s.step(-1)
        }
        return (s, 0x02)
    }

    private mutating func step(_ n: Int) throws {
        func degrees(_ t: Double) throws -> Double {
            let t = t + Double(n) * 0.5
            guard (16...30).contains(t) else { throw Failure("温度は16〜30度の範囲です") }
            return t
        }
        func offset(_ t: Int) throws -> Int {
            guard (-2...2).contains(t + n) else { throw Failure("補正は-2〜+2の範囲です") }
            return t + n
        }
        switch mode {
        case .heat: heat = try degrees(heat)
        case .cool: cool = try degrees(cool)
        case .auto: auto = try offset(auto)
        case .dry: dry = try offset(dry)
        case .blow: throw Failure("送風では温度を変えられません")
        }
    }

    /// 23バイトの信号データ
    func signal(button: UInt8, clock: (UInt8, UInt8) = (14, 10)) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 23)
        b[0] = 0x60; b[1] = 0x38; b[2] = 0x13
        b[3] = power ? mode.code << 1 | 1 : 0
        b[4] = realFan.code
        switch mode {
        case .heat: b[6] = UInt8(((heat - 16) * 10).rounded())
        case .cool: b[6] = UInt8(((cool - 16) * 10).rounded())
        case .blow: b[6] = 0x1E
        case .auto, .dry:
            let n = mode == .auto ? auto : dry
            b[6] = 0x5A
            b[7] = n >= 0 ? UInt8(n) : 4 | UInt8(-n)  // 符号+大きさ (-2は推定)
        }
        b[10] = clock.0; b[11] = clock.1
        b[16] = v ? 0x00 : 0x08
        b[17] = h ? 0x03 : 0x05
        b[19] = button
        b[22] = b[3..<22].reduce(0, ^)
        return b
    }
}

/// 信号データを、リモコン本体が受け付けるパルス幅の列 (16bit リトルエンディアン, Base64) にする
func encodePulses(_ signal: [UInt8]) -> String {
    var p: [UInt16] = [8920, 4465]
    for byte in signal {
        for n in 0..<8 { p += [548, byte >> n & 1 == 1 ? 1727 : 548] }
    }
    p += [548, 30000]
    return Data(p.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }).base64EncodedString()
}
