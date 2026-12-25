import Foundation
import Security

/// 設定の保存。鍵だけはキーチェーンに入れる
enum Store {
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                               kSecAttrService as String: "aircon.device", kSecAttrAccount as String: "ir"]
    static func loadDevice() -> TuyaDevice? {
        var r: CFTypeRef?
        let q = query.merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return try? JSONDecoder().decode(TuyaDevice.self, from: d)
    }
    static func save(_ device: TuyaDevice) throws {
        // 先に消すと、保存に失敗したとき前の鍵まで失うので、上書きする
        let value = [kSecValueData as String: try JSONEncoder().encode(device)] as [String: Any]
        var r = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if r == errSecItemNotFound {
            let add = query.merging(value) { $1 }
                .merging([kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 }
            r = SecItemAdd(add as CFDictionary, nil)
        }
        guard r == errSecSuccess else { throw Failure("鍵をキーチェーンに保存できません (\(r))") }
    }
    static var host: String? {
        get { UserDefaults.standard.string(forKey: "host") }
        set { UserDefaults.standard.set(newValue, forKey: "host") }
    }
    static var state: ACState {
        get { UserDefaults.standard.data(forKey: "state").flatMap { try? JSONDecoder().decode(ACState.self, from: $0) } ?? ACState() }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "state") }
    }
}

/// Mac の show_ios_qr.py が出す QR コードの中身: aircon://setup?id=…&key=…&host=…
struct SetupLink: Identifiable {
    let id = UUID(), device: TuyaDevice, host: String

    init?(_ url: URL) {
        guard url.scheme == "aircon", url.host() == "setup",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ n: String) -> String { items.first { $0.name == n }?.value ?? "" }
        device = TuyaDevice(id: value("id"), key: value("key")); host = value("host")
        guard device.isValid else { return nil }
    }
}

@MainActor
final class Remote: ObservableObject {
    @Published private(set) var state: ACState
    @Published private(set) var device: TuyaDevice?
    @Published private(set) var pending = 0
    @Published private(set) var sentCount = 0
    @Published var error: String?
    private var last: Task<Void, Never>?

    init(state: ACState = Store.state, device: TuyaDevice? = Store.loadDevice()) { self.state = state; self.device = device }

    /// 連打しても順番に1つずつ送る
    func run(_ command: Command) {
        guard device != nil else { return }
        pending += 1
        let previous = last
        last = Task {
            await previous?.value
            do {
                guard let device else { throw Failure("リモコンが登録されていません") }  // 待つ間に登録し直されていたら新しい方
                let next = try state.applying(command)
                try await transmit(encodePulses(next.state.signal(button: next.button)), device)
                state = next.state; Store.state = state
                error = nil; sentCount += 1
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
    func register(_ new: TuyaDevice, host: String) async throws {
        let previous = last
        let work = Task { await previous?.value; try await connect(new, host: host) }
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
