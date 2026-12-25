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
        SecItemDelete(query as CFDictionary)
        let add = query.merging([kSecValueData as String: try JSONEncoder().encode(device),
                                 kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 }
        let r = SecItemAdd(add as CFDictionary, nil)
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
        guard let device else { return }
        pending += 1
        let previous = last
        last = Task {
            await previous?.value
            do {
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

    /// 接続を確かめてから保存する。host が空なら探す
    func register(_ new: TuyaDevice, host: String) async throws {
        guard new.isValid else { throw Failure("IDは英数字、鍵は16文字で入力してください") }
        var address = host
        if address.isEmpty { address = try await new.search() }
        else if try await !new.answers(at: address) { throw Failure("鍵が合っていません") }
        try Store.save(new)
        Store.host = address
        device = new; error = nil
    }
}
