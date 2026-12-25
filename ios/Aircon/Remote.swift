import Foundation
import Security

/// 設定の保存。鍵だけはキーチェーンに入れる
enum Store {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "aircon.device", kSecAttrAccount as String: account]
    }
    static func loadDevice() -> TuyaDevice? { load("ir") }
    static func loadServer() -> SyncServer? { load("sync") }
    static func save(_ device: TuyaDevice) throws { try save(device, "ir") }
    static func save(_ server: SyncServer) throws { try save(server, "sync") }

    private static func load<T: Decodable>(_ account: String) -> T? {
        var r: CFTypeRef?
        let q = query(account).merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
    private static func save<T: Encodable>(_ item: T, _ account: String) throws {
        // 先に消すと、保存に失敗したとき前の鍵まで失うので、上書きする
        let value = [kSecValueData as String: try JSONEncoder().encode(item)] as [String: Any]
        var r = SecItemUpdate(query(account) as CFDictionary, value as CFDictionary)
        if r == errSecItemNotFound {
            let add = query(account).merging(value) { $1 }
                .merging([kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 }
            r = SecItemAdd(add as CFDictionary, nil)
        }
        guard r == errSecSuccess else { throw Failure("鍵をキーチェーンに保存できません (\(r))") }
    }
    static var host: String? {
        get { UserDefaults.standard.string(forKey: "host") }
        set { UserDefaults.standard.set(newValue, forKey: "host") }
    }
    /// 使う温湿度計の MAC アドレス。空なら最初に見つかったもの
    static var meter: String {
        get { UserDefaults.standard.string(forKey: "meter") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "meter") }
    }
    static var reading: Reading? {
        get { UserDefaults.standard.data(forKey: "reading").flatMap { try? JSONDecoder().decode(Reading.self, from: $0) } }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "reading") }
    }
    static var saved: SavedState {
        get {
            func read<T: Decodable>(_ key: String) -> T? {
                UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
            }
            return read("saved") ?? SavedState(state: read("state") ?? ACState())  // state は共有を始める前の版の保存先
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "saved") }
    }
}

/// Mac の show_ios_qr.py が出す QR コードの中身: aircon://setup?id=…&key=…&host=…&meter=…&sync=…&token=…
/// (meter は温湿度計を指定したとき、sync と token は設定を共有するときだけ)
struct SetupLink: Identifiable {
    let id = UUID(), device: TuyaDevice, host: String, meter: String, server: SyncServer?

    init?(_ url: URL) {
        guard url.scheme == "aircon", url.host() == "setup",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ n: String) -> String { items.first { $0.name == n }?.value ?? "" }
        device = TuyaDevice(id: value("id"), key: value("key")); host = value("host")
        meter = Reading.address(value("meter")) == nil ? "" : value("meter")
        let s = SyncServer(url: value("sync"), token: value("token"))
        server = s.isValid ? s : nil
        guard device.isValid else { return nil }
    }
}

@MainActor
final class Remote: ObservableObject {
    @Published private(set) var saved: SavedState { didSet { if saved != oldValue { Store.saved = saved } } }
    @Published private(set) var server: SyncServer?
    @Published private(set) var reachable = true  // 最後に共有先とつながったか
    @Published private(set) var device: TuyaDevice?
    @Published private(set) var meter = Store.meter
    @Published private(set) var pending = 0
    @Published private(set) var sentCount = 0
    @Published var error: String?
    private var last: Task<Void, Never>?

    var state: ACState { saved.state }

    init() { saved = Store.saved; device = Store.loadDevice(); server = Store.loadServer() }

    /// 共有されている設定に合わせる。通信中に操作されたら、そちらを優先する
    func sync(timeout: Double = 5) async {
        guard let server else { return }
        let before = saved
        do {
            let after = try await server.synced(before, timeout: timeout)
            reachable = true
            if saved == before { saved = after }
        } catch {
            if !Task.isCancelled { reachable = false }
        }
    }

    /// 連打しても順番に1つずつ送る
    func run(_ command: Command) {
        guard device != nil else { return }
        pending += 1
        let previous = last
        last = Task {
            await previous?.value
            do {
                guard let device else { throw Failure("リモコンが登録されていません") }  // 待つ間に登録し直されていたら新しい方
                let seen = state
                await sync(timeout: 1)  // つながらなくても手元の設定で操作できる
                let next = try state.applying(command, seen: seen)
                try await transmit(encodePulses(next.state.signal(button: next.button)), device)
                saved.operated(next.state, sharing: server != nil)
                error = nil; sentCount += 1
                await sync(timeout: 1)
            } catch { self.error = error.localizedDescription }
            pending -= 1
        }
    }

    private func transmit(_ pulses: String, _ device: TuyaDevice) async throws {
        if let host = Store.host {
            do { return try await device.send(pulses: pulses, to: host) }
            catch LinkError.unreachable {
                // よその Wi-Fi の中は探し回らない
                guard let own = LocalNetwork.address(), LocalNetwork.prefix(own) == LocalNetwork.prefix(host) else {
                    throw Failure("家のWi-Fiにつないでください")
                }
            }
        }
        let found = try await device.search()  // 本体の IP アドレスが変わったとき
        Store.host = found
        try await device.send(pulses: pulses, to: found)
    }

    /// 接続を確かめてから保存する。送信中の操作と混ざらないよう、同じ順番待ちに入れる
    func register(_ new: TuyaDevice, host: String, meter: String, server: SyncServer?) async throws {
        let previous = last
        let work = Task { 
            await previous?.value
            try await connect(new, host: host)
            Store.meter = meter; self.meter = meter
            if let server { try Store.save(server); self.server = server; await sync() }
        }
        last = Task { _ = await work.result }
        try await work.value
    }

    /// host は前回の値かもしれないので、そこで話せなければ (空のときも) 探す
    private func connect(_ new: TuyaDevice, host: String) async throws {
        guard new.isValid else { throw Failure("IDは英数字、鍵は16文字で入力してください") }
        var known = false
        if !host.isEmpty {
            do { known = try await new.answers(at: host) }
            catch LinkError.denied { throw LinkError.denied }
            catch {}
        }
        let address = known ? host : try await new.search()
        try Store.save(new)
        Store.host = address
        device = new; error = nil
    }
}
