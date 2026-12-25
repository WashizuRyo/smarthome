import CommonCrypto
import Foundation
import Network

// Tuya の LAN 内通信 (プロトコル 3.3)。赤外線リモコン本体の TCP 6668 番と直接やり取りする

struct TuyaFrame {
    static let control: UInt32 = 7, query: UInt32 = 10
    let command: UInt32, code: UInt32, payload: Data

    /// 届いたデータの先頭から1つ取り出す。まだ全部届いていなければ nil
    static func take(from buffer: inout Data) throws -> TuyaFrame? {
        let b = [UInt8](buffer)
        func word(_ i: Int) -> UInt32 { b[i..<i + 4].reduce(0) { $0 << 8 | UInt32($1) } }
        guard b.count >= 16 else { return nil }
        let length = Int(word(12)), end = 16 + length
        guard word(0) == 0x55AA, (12...4096).contains(length) else { throw Failure("リモコン本体の応答を読み取れません") }
        guard b.count >= end else { return nil }
        guard word(end - 8) == crc32(b[..<(end - 8)]) else { throw Failure("リモコン本体の応答が壊れています") }
        buffer = Data(b[end...])
        return TuyaFrame(command: word(8), code: word(16), payload: Data(b[20..<(end - 8)]))
    }
}

func crc32<S: Sequence>(_ bytes: S) -> UInt32 where S.Element == UInt8 {
    // 1つの式にまとめると型推論が重く、CI でコンパイルが時間切れになる
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in bytes {
        crc ^= UInt32(byte)
        for _ in 0..<8 {
            let carry = crc & 1 == 1
            crc >>= 1
            if carry { crc ^= 0xEDB8_8320 }
        }
    }
    return ~crc
}

struct TuyaDevice: Codable, Equatable {
    var id: String, key: String

    var isValid: Bool { !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } && key.utf8.count == 16 }

    func controlFrame(pulses: String, time: Int = Int(Date().timeIntervalSince1970)) -> Data {
        let ir = #"{\"control\":\"send_ir\",\"type\":0,\"head\":\"\",\"key1\":\"1\#(pulses)\"}"#
        let json = #"{"devId":"\#(id)","uid":"\#(id)","t":"\#(time)","dps":{"201":"\#(ir)"}}"#
        return frame(TuyaFrame.control, Data("3.3".utf8) + Data(count: 12) + crypt(kCCEncrypt, Data(json.utf8))!)
    }
    func queryFrame(time: Int = Int(Date().timeIntervalSince1970)) -> Data {
        frame(TuyaFrame.query, crypt(kCCEncrypt, Data(#"{"gwId":"\#(id)","devId":"\#(id)","uid":"\#(id)","t":"\#(time)"}"#.utf8))!)
    }
    /// 鍵が合っているときだけ文章として読める
    func decrypt(_ payload: Data) -> String? {
        let body = payload.starts(with: Data("3.3".utf8)) ? payload.dropFirst(15) : payload
        guard !body.isEmpty, body.count % 16 == 0, let d = crypt(kCCDecrypt, Data(body)), !d.isEmpty else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private func frame(_ command: UInt32, _ payload: Data) -> Data {
        func words(_ w: UInt32...) -> Data { Data(w.flatMap { (x: UInt32) -> [UInt8] in withUnsafeBytes(of: x.bigEndian) { Array($0) } }) }
        let d = words(0x55AA, 1, command, UInt32(payload.count + 8)) + payload
        return d + words(crc32(d), 0xAA55)
    }
    private func crypt(_ operation: Int, _ data: Data) -> Data? {
        let input = [UInt8](data), k = [UInt8](key.utf8)
        var out = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128), n = 0
        let r = CCCrypt(CCOperation(operation), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode),
                        k, k.count, nil, input, input.count, &out, out.count, &n)
        return r == kCCSuccess ? Data(out[..<n]) : nil
    }
}

// MARK: - 通信

enum LinkError: LocalizedError {
    case unreachable, denied, noResponse
    var errorDescription: String? {
        switch self {
        case .unreachable: return "リモコン本体につながりません。電源とWi-Fiを確認してください"
        case .denied: return "ローカルネットワークの使用を許可してから、もう一度操作してください (設定 → プライバシーとセキュリティ → ローカルネットワーク)"
        case .noResponse: return "リモコン本体から応答がありません。送信できたか分からないため、エアコンを確認してください"
        }
    }
}

/// 1回つないで1つ送り、指定した種類の応答を1つ待つ
private final class Exchange: @unchecked Sendable {  // 状態の変更はすべて queue の上で行う
    private let queue = DispatchQueue(label: "tuya.exchange")
    private let connection: NWConnection, request: Data, reply: UInt32
    private var buffer = Data(), sent = false
    private var done: CheckedContinuation<TuyaFrame, Error>?

    init(host: String, request: Data, reply: UInt32) {
        let p = NWParameters.tcp
        p.prohibitedInterfaceTypes = [.cellular]
        connection = NWConnection(host: NWEndpoint.Host(host), port: 6668, using: p)
        self.request = request; self.reply = reply
    }
    func run(connectTimeout: Double) async throws -> TuyaFrame {
        try await withCheckedThrowingContinuation { c in
            queue.async { [self] in
                done = c
                connection.stateUpdateHandler = { [self] state in
                    switch state {
                    case .ready: send()
                    case .waiting, .failed:
                        let denied = connection.currentPath?.unsatisfiedReason == .localNetworkDenied
                        finish(.failure(denied ? LinkError.denied : sent ? .noResponse : .unreachable))
                    default: break
                    }
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + connectTimeout) { [self] in
                    if !sent { finish(.failure(LinkError.unreachable)) }
                }
            }
        }
    }
    private func send() {
        guard done != nil, !sent else { return }
        sent = true
        connection.send(content: request, completion: .contentProcessed { [self] e in
            if e != nil { finish(.failure(LinkError.noResponse)) }
        })
        queue.asyncAfter(deadline: .now() + 3) { [self] in finish(.failure(LinkError.noResponse)) }
        receive()
    }
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] data, _, closed, error in
            guard done != nil else { return }
            buffer.append(data ?? Data())
            do {
                while let f = try TuyaFrame.take(from: &buffer) {
                    if f.command == reply { return finish(.success(f)) }
                }
            } catch { return finish(.failure(error)) }
            if closed || error != nil { finish(.failure(LinkError.noResponse)) } else { receive() }
        }
    }
    private func finish(_ r: Result<TuyaFrame, Error>) {
        guard let c = done else { return }
        done = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        c.resume(with: r)
    }
}

extension TuyaDevice {
    func send(pulses: String, to host: String) async throws {
        let r = try await Exchange(host: host, request: controlFrame(pulses: pulses), reply: TuyaFrame.control).run(connectTimeout: 3)
        guard r.code == 0 else { throw Failure("リモコン本体が操作を受け付けませんでした。鍵が合っているか確認してください") }
    }
    /// この鍵で話せる相手かどうか。赤外線は出さない
    func answers(at host: String, connectTimeout: Double = 3) async throws -> Bool {
        let r = try await Exchange(host: host, request: queryFrame(), reply: TuyaFrame.query).run(connectTimeout: connectTimeout)
        return decrypt(r.payload) != nil
    }
    /// 同じ Wi-Fi の中 (自分と先頭3つの数字が同じ 254 台分) から探す。
    /// 本体の自己紹介 (UDP ブロードキャスト) は、iOS では Apple の特別な許可がないと受け取れない
    func search() async throws -> String {
        guard let own = LocalNetwork.address() else { throw Failure("Wi-Fiにつながっていません") }
        let prefix = LocalNetwork.prefix(own)
        return try await withThrowingTaskGroup(of: String?.self) { group in
            var hosts = (1...254).map { prefix + String($0) }.filter { $0 != own }.makeIterator()
            func next() {
                guard let host = hosts.next() else { return }
                group.addTask {
                    do { return try await answers(at: host, connectTimeout: 1.5) ? host : nil }
                    catch LinkError.denied { throw LinkError.denied }
                    catch { return nil }
                }
            }
            for _ in 0..<64 { next() }
            while let found = try await group.next() {
                if let found { group.cancelAll(); return found }
                next()
            }
            throw Failure("同じWi-Fiの中にリモコン本体が見つかりません。電源、Wi-Fi、鍵を確認してください")
        }
    }
}

enum LocalNetwork {
    static func prefix(_ ip: String) -> String { ip.split(separator: ".").prefix(3).joined(separator: ".") + "." }

    /// Wi-Fi (en0) の IPv4 アドレス
    static func address() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        for i in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let a = i?.pointee, let sa = a.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  String(cString: a.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }
}
