import AppKit
import Carbon.HIToolbox
import CoreBluetooth
import ServiceManagement
import SwiftUI
import UserNotifications

// MARK: - 状態

struct ACState: Decodable {
    var power = false, mode = "heat", fan = "auto", v = false, h = false
    var heat = 22.0, cool = 26.0, auto = 0.0, dry = 0.0
    var at: Double?, by: String?, unsynced: Bool?  // 操作した時刻 (ミリ秒) と機器。共有を始める前のファイルにはない

    static func load(_ dir: String) -> ACState {
        guard let d = FileManager.default.contents(atPath: dir + "/state.json"),
              let s = try? JSONDecoder().decode(ACState.self, from: d) else { return ACState() }
        return s
    }
    /// 「iPhoneから 18:05」
    var origin: String {
        guard let at else { return "最後にMacから送った設定" }
        let date = Date(timeIntervalSince1970: at / 1000), f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = Calendar.current.isDateInToday(date) ? "H:mm" : "M/d H:mm"
        return "\(by == "iphone" ? "iPhone" : "Mac")から \(f.string(from: date))"
    }
    var modeName: String { ["heat": "暖房", "cool": "冷房", "auto": "自動", "dry": "除湿", "blow": "送風"][mode] ?? mode }
    /// 除湿は風量固定、送風は自動・パワフル不可 (ac.py と同じ規則)
    var realFan: String {
        if mode == "dry" { return "auto" }
        if mode == "blow" && (fan == "auto" || fan == "powerful") { return "quiet" }
        return fan
    }
    var tempText: String {
        switch mode {
        case "heat": return String(format: "%.1f°", heat)
        case "cool": return String(format: "%.1f°", cool)
        case "auto": return String(format: "%+.0f", auto)
        case "dry": return String(format: "%+.0f", dry)
        default: return "—"
        }
    }
}

// MARK: - 操作の一覧 (ショートカットは基本 ⌃⌥⌘ + キー、温度は fn + キー)

struct Action: Identifiable {
    let id: String, title: String, key: String, code: Int
    var fn = false
    var alt: Int? = nil  // HHKB 用: Fn+C=PSc(F13) / Fn+V=Ins(Help) を割り当てて受ける (Fn+Z/X は HHKB の予約キー)
    var hhkb = ""
    var label: String { (fn ? "fn \(key)" : "⌃⌥⌘\(key)") + (hhkb.isEmpty ? "" : "　HHKB: Fn \(hhkb)") }
    var mods: UInt32 { UInt32(fn ? kEventKeyModifierFnMask : cmdKey | optionKey | controlKey) }
    let args: (ACState) -> [String]
}

let actions: [Action] = [
    Action(id: "heat", title: "暖房", key: "H", code: kVK_ANSI_H) { _ in ["heat"] },
    Action(id: "cool", title: "冷房", key: "C", code: kVK_ANSI_C) { _ in ["cool"] },
    Action(id: "auto", title: "自動", key: "A", code: kVK_ANSI_A) { _ in ["auto"] },
    Action(id: "dry", title: "除湿", key: "D", code: kVK_ANSI_D) { _ in ["dry"] },
    Action(id: "blow", title: "送風", key: "B", code: kVK_ANSI_B) { _ in ["blow"] },
    Action(id: "off", title: "停止", key: "S", code: kVK_ANSI_S) { _ in ["off"] },
    Action(id: "on", title: "前回の設定で運転", key: "R", code: kVK_ANSI_R) { _ in ["on"] },
    Action(id: "up", title: "温度を上げる", key: "X", code: kVK_ANSI_X, fn: true, alt: kVK_Help, hhkb: "V") { _ in ["up"] },
    Action(id: "down", title: "温度を下げる", key: "Z", code: kVK_ANSI_Z, fn: true, alt: kVK_F13, hhkb: "C") { _ in ["down"] },
    Action(id: "fan.auto", title: "風量 自動", key: "0", code: kVK_ANSI_0) { _ in ["fan", "auto"] },
    Action(id: "fan.quiet", title: "風量 しずか", key: "Z", code: kVK_ANSI_Z) { _ in ["fan", "quiet"] },
    Action(id: "fan.1", title: "風量 1", key: "1", code: kVK_ANSI_1) { _ in ["fan", "1"] },
    Action(id: "fan.2", title: "風量 2", key: "2", code: kVK_ANSI_2) { _ in ["fan", "2"] },
    Action(id: "fan.3", title: "風量 3", key: "3", code: kVK_ANSI_3) { _ in ["fan", "3"] },
    Action(id: "fan.4", title: "風量 4", key: "4", code: kVK_ANSI_4) { _ in ["fan", "4"] },
    Action(id: "fan.powerful", title: "風量 パワフル", key: "P", code: kVK_ANSI_P) { _ in ["fan", "powerful"] },
    Action(id: "v", title: "上下スイング", key: "V", code: kVK_ANSI_V) { ["v", $0.v ? "off" : "on"] },
    Action(id: "h", title: "左右スイング", key: "L", code: kVK_ANSI_L) { ["h", $0.h ? "off" : "on"] },
]
let showWindowKey = (key: "W", code: kVK_ANSI_W)

// MARK: - 通知の文章 (1行目: 変わった結果 / 2行目: 今の設定)

func message(_ id: String, _ s: ACState) -> (String, String) {
    let temp: String
    switch s.mode {
    case "heat": temp = String(format: "%g度", s.heat)
    case "cool": temp = String(format: "%g度", s.cool)
    case "auto": temp = s.auto == 0 ? "標準の温度" : String(format: "標準%+g度", s.auto)
    case "dry": temp = s.dry == 0 ? "標準の温度" : String(format: "標準%+g度", s.dry)
    default: temp = ""
    }
    let fanName = ["auto": "自動", "quiet": "しずか", "powerful": "パワフル"][s.realFan] ?? s.realFan
    let mode = temp.isEmpty ? s.modeName : "\(s.modeName) \(temp)", fan = "風量 \(fanName)"
    switch id {
    case "off": return ("エアコンを止めました", "")
    case "up": return ("\(temp)に上げました", "\(s.modeName)・\(fan)")
    case "down": return ("\(temp)に下げました", "\(s.modeName)・\(fan)")
    case "v": return ("上下スイングを\(s.v ? "始めました" : "止めました")", "\(mode)・\(fan)")
    case "h": return ("左右スイングを\(s.h ? "始めました" : "止めました")", "\(mode)・\(fan)")
    case _ where id.hasPrefix("fan."): return ("風量を「\(fanName)」にしました", mode)
    default: return ("\(s.modeName)をつけました", temp.isEmpty ? fan : "\(temp)・\(fan)")
    }
}
func failure(_ text: String) -> (String, String) {
    let link = ["送信エラー", "接続", "見つかりません", "応答", "起動", "Error"].contains { text.contains($0) }
    return (link ? "送信できませんでした" : "変更できませんでした", text)
}

// MARK: - 実行

final class Controller: ObservableObject {
    static let shared = Controller()
    let dir = Bundle.main.object(forInfoDictionaryKey: "ACProjectDir") as? String ?? ""
    @Published var state = ACState()
    @Published var pending = 0
    @Published var reachable = true  // 最後に共有先とつながったか
    @Published var error: String?
    @Published var badKeys: [String] = []
    @Published var login = SMAppService.mainApp.status == .enabled
    var onChange: (() -> Void)?
    private let queue = DispatchQueue(label: "ac.send")  // 連打しても順番に1つずつ送る
    private var syncing = false, lastSync = Date.distantPast

    init() { state = ACState.load(dir) }
    func reload() { state = ACState.load(dir); onChange?() }

    /// iPhone の操作を取り込む。画面が見えている間は5秒ごと、メニューバーだけのときは30秒ごと
    func startSync(visible: @escaping () -> Bool) {
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, visible() || Date().timeIntervalSince(lastSync) >= 29 else { return }
            sync()
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
    }
    func sync() {
        guard !syncing, FileManager.default.fileExists(atPath: dir + "/sync.json") else { return }
        syncing = true; lastSync = Date()
        DispatchQueue.global(qos: .utility).async { [self] in
            let (ok, _) = exec(["sync"])
            DispatchQueue.main.async { [self] in syncing = false; reachable = ok; reload() }
        }
    }

    func run(_ id: String) {
        guard let a = actions.first(where: { $0.id == id }) else { return }
        pending += 1
        queue.async { [self] in
            let (ok, text) = exec(a.args(ACState.load(dir)))
            DispatchQueue.main.async { [self] in
                pending -= 1
                error = ok ? nil : text
                reload()
                let m = ok ? message(id, state) : failure(text)
                notify(m.0, m.1)
            }
        }
    }

    func setLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { self.error = "ログイン時の起動を変更できません: \(error.localizedDescription)" }
        login = SMAppService.mainApp.status == .enabled
    }

    private func exec(_ args: [String]) -> (Bool, String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: dir + "/.venv/bin/python")
        p.arguments = ["-B", dir + "/ac.py"] + args
        p.currentDirectoryURL = URL(fileURLWithPath: dir)
        p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (false, "ac.py を起動できません: \(error.localizedDescription)") }
        let killer = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: killer)
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit(); killer.cancel()
        let last = out.split(separator: "\n").last.map(String.init) ?? "応答がありません"
        return (p.terminationStatus == 0, last.replacingOccurrences(of: "送信しました: ", with: ""))
    }

    private func notify(_ title: String, _ body: String) {
        let c = UNUserNotificationCenter.current(), n = UNMutableNotificationContent()
        n.title = title; n.body = body
        c.removeAllDeliveredNotifications()  // 通知センターに溜めない
        c.add(UNNotificationRequest(identifier: UUID().uuidString, content: n, trigger: nil))
    }
}

// MARK: - 室温 (SwitchBot 温湿度計プラスの発信を Bluetooth で直接読む。クラウド不要)

/// メーカーデータ: [0-1]=SwitchBot 0x0969, [2-7]=機器の番号, [10]=小数, [11]=符号+整数, [12]=湿度
func parseMeter(_ d: Data, id: [UInt8]?) -> (temp: Double, humidity: Int)? {
    let b = [UInt8](d)
    guard b.count >= 13, b[0] == 0x69, b[1] == 0x09, id == nil || Array(b[2..<8]) == id else { return nil }
    let v = Double(b[11] & 0x7F) + Double(b[10] & 0x0F) / 10, h = Int(b[12] & 0x7F)
    guard b[10] & 0x0F < 10, v <= 80, h <= 100 else { return nil }
    return (b[11] & 0x80 != 0 ? v : -v, h)
}

final class Meter: NSObject, ObservableObject, CBCentralManagerDelegate {
    static let shared = Meter()
    /// config.json の meter_mac (例 "AA:BB:CC:DD:EE:FF")。なければ最初に見つかった温湿度計を使う
    static let id: [UInt8]? = {
        guard let d = FileManager.default.contents(atPath: Controller.shared.dir + "/config.json"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let m = j["meter_mac"] as? String else { return nil }
        let b = m.split(separator: ":").compactMap { UInt8($0, radix: 16) }
        return b.count == 6 ? b : nil
    }()
    /// SwitchBot の機種記号: T=温湿度計, i=温湿度計プラス
    static func isMeter(_ a: [String: Any]) -> Bool {
        let sd = (a[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data])?[CBUUID(string: "FD3D")]
        return sd?.first.map { [0x54, 0x69].contains($0 & 0x7F) } ?? false
    }
    @Published var temp: Double?
    @Published var humidity = 0
    @Published var updated = Date.distantPast
    @Published var status = "温度計を探しています…"
    var onChange: (() -> Void)?
    private var central: CBCentralManager!
    private var startedAt = Date()

    func start() {
        // 起動直後は前回の値を出しておく (1時間以内のもの)
        let d = UserDefaults.standard
        if let t = d.object(forKey: "roomTemp") as? Double, let at = d.object(forKey: "roomAt") as? Date,
           Date().timeIntervalSince(at) < 3600 {
            temp = t; humidity = d.integer(forKey: "roomHumidity"); updated = at
        }
        startedAt = Date()
        central = CBCentralManager(delegate: self, queue: .main)
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.tick() }
    }
    private func tick() {
        if temp != nil, Date().timeIntervalSince(max(updated, startedAt)) > 900 {  // 15分届かなければ古い値を出さない
            temp = nil; status = "温度計の電波が届いていません"; onChange?()
        }
        scan()
    }
    private func scan() {  // 1回読めたら止め、次は1分後 (電池の節約)
        guard central.state == .poweredOn, !central.isScanning else { return }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn: status = "温度計を探しています…"; scan()
        case .unauthorized: status = "室温の表示にはBluetoothの許可が必要です"
        case .poweredOff: status = "Bluetoothがオフです"
        default: break
        }
    }
    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData a: [String: Any], rssi: NSNumber) {
        guard Meter.id != nil || Meter.isMeter(a),
              let d = a[CBAdvertisementDataManufacturerDataKey] as? Data, let m = parseMeter(d, id: Meter.id) else { return }
        temp = m.temp; humidity = m.humidity; updated = Date()
        let u = UserDefaults.standard
        u.set(m.temp, forKey: "roomTemp"); u.set(m.humidity, forKey: "roomHumidity"); u.set(updated, forKey: "roomAt")
        c.stopScan(); onChange?()
    }
}

// MARK: - 画面

struct KeyButton: View {
    let id: String, label: String
    var on = false, tint = Color.accentColor
    @ObservedObject var c = Controller.shared
    var body: some View {
        let a = actions.first { $0.id == id }!
        Button { c.run(id) } label: {
            VStack(spacing: 2) {
                Text(label).font(.system(size: 14, weight: .semibold))
                Text(a.label).font(.system(size: 10)).opacity(0.65)
            }
            .frame(maxWidth: .infinity, minHeight: 42)
            .foregroundStyle(on ? Color.white : Color.primary)
            .background(on ? tint : Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(a.title)
    }
}

struct ContentView: View {
    @ObservedObject var c = Controller.shared
    @ObservedObject var meter = Meter.shared
    var tint: Color { ["heat": .orange, "cool": .blue, "dry": .teal, "auto": .green][c.state.mode] ?? .gray }

    func section<V: View>(_ t: String, @ViewBuilder _ v: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t).font(.caption).foregroundStyle(.secondary); v()
        }
    }
    var body: some View {
        let s = c.state
        VStack(spacing: 16) {
            VStack(spacing: 0) {
                Text(s.power ? s.modeName : "停止中").font(.headline)
                    .foregroundStyle(s.power ? tint : .secondary)
                Text(s.tempText).font(.system(size: 60, weight: .light, design: .rounded))
                    .monospacedDigit().opacity(s.power ? 1 : 0.35)
                Text(c.pending > 0 ? "送信中…" : (s.unsynced == true || !c.reachable ? "未同期・" : "") + s.origin).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                if let t = meter.temp {
                    Label(String(format: "室温 %.1f°", t), systemImage: "thermometer.medium")
                    Label("湿度 \(meter.humidity)%", systemImage: "humidity")
                    Text(meter.updated, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.secondary)
                } else { Text(meter.status).font(.callout).foregroundStyle(.secondary) }
            }
            .font(.title3).monospacedDigit().padding(.vertical, 8).frame(maxWidth: .infinity)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
            HStack(spacing: 8) { KeyButton(id: "down", label: "−"); KeyButton(id: "up", label: "＋") }
            section("運転") {
                HStack(spacing: 8) {
                    ForEach(["heat", "cool", "auto", "dry", "blow"], id: \.self) { m in
                        KeyButton(id: m, label: actions.first { $0.id == m }!.title, on: s.power && s.mode == m, tint: tint)
                    }
                }
                HStack(spacing: 8) {
                    KeyButton(id: "off", label: "停止", on: !s.power, tint: .gray)
                    KeyButton(id: "on", label: "前回の設定で運転")
                }
            }
            section("風量") {
                HStack(spacing: 8) {
                    ForEach([("auto", "自動"), ("quiet", "しずか"), ("1", "1"), ("2", "2"), ("3", "3"), ("4", "4"), ("powerful", "パワフル")], id: \.0) { f in
                        KeyButton(id: "fan." + f.0, label: f.1, on: s.power && s.realFan == f.0, tint: tint)
                    }
                }
            }
            section("風向") {
                HStack(spacing: 8) {
                    KeyButton(id: "v", label: "上下スイング", on: s.power && s.v, tint: tint)
                    KeyButton(id: "h", label: "左右スイング", on: s.power && s.h, tint: tint)
                }
            }
            if let e = c.error { Text(e).font(.callout).foregroundStyle(.red) }
            if !c.badKeys.isEmpty { Text("使えないショートカット: " + c.badKeys.joined(separator: " ")).font(.caption).foregroundStyle(.red) }
            HStack {
                Toggle("ログイン時に起動", isOn: Binding(get: { c.login }, set: { c.setLogin($0) })).toggleStyle(.checkbox)
                Spacer()
                Text("⌃⌥⌘\(showWindowKey.key) でこの画面を表示").foregroundStyle(.secondary)
            }.font(.caption)
        }
        .padding(20).frame(width: 540)
    }
}

// MARK: - アプリ本体

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var window: NSWindow!, item: NSStatusItem!, clockTimer: Timer?, lastShown = ""
    let c = Controller.shared

    func applicationDidFinishLaunching(_ n: Notification) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert]) { ok, e in
            NSLog("notification authorized=%d %@", ok ? 1 : 0, e?.localizedDescription ?? "")
        }
        buildMenus()
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "エアコン"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: ContentView())
        window.center()
        c.onChange = { [weak self] in self?.updateStatus() }
        Meter.shared.onChange = { [weak self] in self?.updateStatus() }
        Meter.shared.start()
        startClock()
        c.startSync { [weak self] in self?.window.occlusionState.contains(.visible) == true }
        for (c, n) in [(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
                       (NotificationCenter.default, .NSSystemClockDidChange), (NotificationCenter.default, .NSSystemTimeZoneDidChange)] {
            c.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.startClock() }
        }
        registerHotKeys(); showWindow()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool { showWindow(); return true }
    func applicationDidBecomeActive(_ n: Notification) { c.reload(); c.sync() }

    // アプリが前面にあるときも通知を出す
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) { done([.banner]) }
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) { showWindow(); done() }

    @objc func showWindow() { c.reload(); c.sync(); NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil) }
    @objc func menuAction(_ m: NSMenuItem) { c.run(m.representedObject as! String) }

    let clock: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "ja_JP"); f.dateFormat = "M月d日(E)  H:mm"; return f
    }()
    /// 毎分0秒に時刻を更新する
    func startClock() {
        updateStatus()
        let next = Calendar.current.nextDate(after: Date(), matching: DateComponents(second: 0), matchingPolicy: .nextTime)!
        let t = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in self?.startClock() }
        t.tolerance = 0
        clockTimer?.invalidate(); clockTimer = t
        RunLoop.main.add(t, forMode: .common)  // メニューを開いている間も進める
    }
    /// 文字とアイコンを1枚の絵にする (テンプレート画像なので、色はメニューバーに自動で合う)
    func statusImage(_ date: String, _ parts: [(String, String)]) -> NSImage {
        let font = item.button!.font!
        let str = NSMutableAttributedString()
        for (icon, value) in parts {
            let cfg = NSImage.SymbolConfiguration(pointSize: font.pointSize, weight: .regular)
            if let img = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
                let at = NSTextAttachment(); at.image = img
                at.bounds = NSRect(x: 0, y: (font.capHeight - img.size.height) / 2, width: img.size.width, height: img.size.height)
                str.append(NSAttributedString(attachment: at))
            }
            str.append(NSAttributedString(string: (value.isEmpty ? "" : " " + value) + "・"))
        }
        str.append(NSAttributedString(string: date))
        str.addAttributes([.font: font, .foregroundColor: NSColor.black], range: NSRange(location: 0, length: str.length))
        let size = str.size()
        let img = NSImage(size: NSSize(width: ceil(size.width), height: ceil(size.height)), flipped: false) { str.draw(in: $0); return true }
        img.isTemplate = true
        return img
    }
    @objc func toggleIcons(_ m: NSMenuItem) {
        let on = !UserDefaults.standard.bool(forKey: "menuBarIcons")
        UserDefaults.standard.set(on, forKey: "menuBarIcons")
        m.state = on ? .on : .off
        updateStatus()
    }
    func updateStatus() {
        // (アイコン, 文字の名前, 値)
        var parts: [(String, String, String)] = []
        // 値がないときも同じ幅の「--」を出し、表示が伸び縮みしないようにする
        let m = Meter.shared
        parts.append(("thermometer.medium", "室温", m.temp.map { String(format: "%.1f°", $0) } ?? "--.-°"))
        parts.append(("humidity", "湿度", m.temp == nil ? "--%" : "\(m.humidity)%"))
        if c.state.power {
            let icon = ["heat": "flame.fill", "cool": "snowflake", "auto": "a.circle", "dry": "drop.fill", "blow": "fan.fill"][c.state.mode] ?? "air.conditioner.horizontal"
            parts.append((icon, c.state.modeName, c.state.mode == "blow" ? "" : c.state.tempText))
        }
        let date = clock.string(from: Date())
        let text = (parts.map { $0.2.isEmpty ? $0.1 : "\($0.1) \($0.2)" } + [date]).joined(separator: "・")
        let icons = UserDefaults.standard.bool(forKey: "menuBarIcons")
        let shown = "\(icons) \(text)"
        if shown == lastShown { return }  // 変化がなければ描き直さない
        lastShown = shown
        item.button?.title = icons ? "" : text
        item.button?.image = icons ? statusImage(date, parts.map { ($0.0, $0.2) }) : nil
        item.button?.setAccessibilityTitle(text)
        item.button?.toolTip = text
    }
    func buildMenus() {
        let main = NSMenu(), sub = NSMenu(), top = NSMenuItem()
        sub.addItem(withTitle: "ウインドウを閉じる", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        sub.addItem(withTitle: "エアコンを終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        top.submenu = sub; main.addItem(top); NSApp.mainMenu = main

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        let menu = NSMenu()
        for a in actions {
            if ["off", "up", "fan.auto", "v"].contains(a.id) { menu.addItem(.separator()) }
            let m = NSMenuItem(title: "\(a.title)　\(a.label)", action: #selector(menuAction), keyEquivalent: "")
            m.representedObject = a.id; m.target = self; menu.addItem(m)
        }
        menu.addItem(.separator())
        let w = NSMenuItem(title: "ウインドウを表示　⌃⌥⌘\(showWindowKey.key)", action: #selector(showWindow), keyEquivalent: "")
        w.target = self; menu.addItem(w)
        UserDefaults.standard.register(defaults: ["menuBarIcons": true])
        let ic = NSMenuItem(title: "メニューバーをアイコンで表示", action: #selector(toggleIcons), keyEquivalent: "")
        ic.target = self; ic.state = UserDefaults.standard.bool(forKey: "menuBarIcons") ? .on : .off
        menu.addItem(ic)
        menu.addItem(withTitle: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        item.menu = menu
    }

    func registerHotKeys() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, ev, _ in
            var id = EventHotKeyID()
            GetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            let i = Int(id.id)
            DispatchQueue.main.async {
                if i < actions.count { Controller.shared.run(actions[i].id) }
                else { (NSApp.delegate as? AppDelegate)?.showWindow() }
            }
            return noErr
        }, 1, &spec, nil, nil)
        func add(_ i: Int, _ label: String, _ code: Int, _ mods: UInt32) {
            var ref: EventHotKeyRef?
            let r = RegisterEventHotKey(UInt32(code), mods, EventHotKeyID(signature: 0x4143_4B59, id: UInt32(i)),
                                        GetApplicationEventTarget(), 0, &ref)
            if r != noErr { c.badKeys.append(label) }
        }
        for (i, a) in actions.enumerated() {
            add(i, a.label, a.code, a.mods)
            if let alt = a.alt { add(i, a.label + " (HHKB)", alt, 0) }
        }
        add(actions.count, "⌃⌥⌘" + showWindowKey.key, showWindowKey.code, UInt32(cmdKey | optionKey | controlKey))
        NSLog("hotkeys failed=%d", c.badKeys.count)
    }
}

if CommandLine.arguments.contains("--print-messages") {  // 文章と室温の読み取りの確認用 (送信はしない)
    for t in [[2, 0x94, 0x3A], [5, 0x03, 0x28], [2, 0x94]] as [[UInt8]] {  // 20.2度58% / -3.5度40% / 不正
        print("meter:", parseMeter(Data([0x69, 0x09, 1, 2, 3, 4, 5, 6, 0x14, 0x03] + t), id: [1, 2, 3, 4, 5, 6]) as Any)
    }
    var s = ACState(); s.power = true
    for (id, f) in [("heat", { }), ("up", { s.heat = 22.5 }), ("down", { s.heat = 22 }), ("fan.quiet", { s.fan = "quiet" }),
                    ("v", { s.v = true }), ("v", { s.v = false }), ("cool", { s.mode = "cool" }), ("auto", { s.mode = "auto" }),
                    ("up", { s.auto = 1 }), ("dry", { s.mode = "dry" }), ("blow", { s.mode = "blow" }), ("off", { s.power = false })] as [(String, () -> Void)] {
        f(); let m = message(id, s); print("\(id): \(m.0) | \(m.1)")
    }
    for t in ["温度は16〜30、0.5刻みで指定してください", "LAN内にリモコン本体が見つかりません。電源とWi-Fiを確認してください。"] { print(failure(t)) }
    exit(0)
}

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApp.setActivationPolicy(.regular)
NSApp.run()
