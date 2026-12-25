import CoreBluetooth
import Foundation

// 室温と湿度。SwitchBot 温湿度計の発信を Bluetooth で直接読む (Mac は app/main.swift。クラウドも Mac も通さない)

struct Reading: Codable, Equatable {
    var temp: Double, humidity: Int, at = Date()
    var meter = ""  // 読んだときの温湿度計の指定。変わったら前の値は出さない

    /// メーカーデータ: [0-1]=SwitchBot 0x0969, [2-7]=機器の番号, [10]=小数, [11]=符号+整数, [12]=湿度
    init?(_ data: Data, meter: String) {
        let b = [UInt8](data), id = Reading.address(meter)
        guard b.count >= 13, b[0] == 0x69, b[1] == 0x09, id == nil || Array(b[2..<8]) == id else { return nil }
        let v = Double(b[11] & 0x7F) + Double(b[10] & 0x0F) / 10, h = Int(b[12] & 0x7F)
        guard b[10] & 0x0F < 10, v <= 80, h <= 100 else { return nil }
        temp = b[11] & 0x80 != 0 ? v : -v; humidity = h; self.meter = meter
    }
    /// "AA:BB:CC:DD:EE:FF" を6バイトにする。形が違えば nil
    static func address(_ s: String) -> [UInt8]? {
        let b = s.split(separator: ":").compactMap { UInt8($0, radix: 16) }
        return b.count == 6 ? b : nil
    }
    /// 開いたときは1時間以内の値を出す。そのあと15分届かなければ出さない
    func isUsable(openedAt: Date, now: Date = Date()) -> Bool {
        openedAt.timeIntervalSince(at) < 3600 && now.timeIntervalSince(max(at, openedAt)) <= 900
    }
}

final class Meter: NSObject, ObservableObject, CBCentralManagerDelegate {
    enum Status: String {
        case searching = "温度計を探しています…"
        case silent = "温度計の電波が届いていません"
        case denied = "室温の表示にはBluetoothの許可が必要です"
        case off = "Bluetoothがオフです"
        case unsupported = "この機器ではBluetoothを使えません"
    }
    @Published private(set) var reading: Reading?
    @Published private(set) var status = Status.searching
    private var central: CBCentralManager?
    private var meter = "", openedAt = Date(), active = false

    /// 画面を開いたとき。meter が空なら、最初に見つかった温湿度計を使う
    func start(_ meter: String) {
        self.meter = meter; openedAt = Date(); active = true
        let last = reading ?? Store.reading
        reading = last?.meter == meter && last?.isUsable(openedAt: openedAt) == true ? last : nil
        if let central { centralManagerDidUpdateState(central) }
        else { central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false]) }
    }
    func stop() {
        active = false
        if central?.state == .poweredOn { central?.stopScan() }
    }
    /// 1分ごとに呼ぶ。1回読めたら受信を止めるので、次の値を読み始める (電池の節約)
    func refresh() {
        guard central?.state == .poweredOn else { return }
        if let r = reading, !r.isUsable(openedAt: openedAt) { reading = nil }
        if reading == nil, Date().timeIntervalSince(openedAt) > 900 { status = .silent }
        scan()
    }
    private func scan() {
        guard active, let central, central.state == .poweredOn, !central.isScanning else { return }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn: status = .searching; scan()
        case .unauthorized: status = .denied; reading = nil
        case .poweredOff: status = .off; reading = nil
        case .unsupported: status = .unsupported; reading = nil
        default: break
        }
    }
    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData a: [String: Any], rssi: NSNumber) {
        guard active, Reading.address(meter) != nil || Meter.isMeter(a),
              let d = a[CBAdvertisementDataManufacturerDataKey] as? Data, let r = Reading(d, meter: meter) else { return }
        reading = r; status = .searching; Store.reading = r
        c.stopScan()
    }
    /// SwitchBot の機種記号: T=温湿度計, i=温湿度計プラス
    private static func isMeter(_ a: [String: Any]) -> Bool {
        let sd = (a[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data])?[CBUUID(string: "FD3D")]
        return sd?.first.map { [0x54, 0x69].contains($0 & 0x7F) } ?? false
    }
}
