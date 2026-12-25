import SwiftUI

struct RemoteView: View {
    @ObservedObject var remote: Remote
    let openSettings: () -> Void
    @StateObject private var meter = Meter()
    @Environment(\.scenePhase) private var phase
    private var s: ACState { remote.state }
    private var tint: Color { [.heat: .orange, .cool: .blue, .dry: .teal, .auto: .green][s.mode] ?? .gray }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                header
                RoomView(reading: meter.reading, status: meter.status)
                if let e = remote.error {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 12) {
                    button("minus", "温度を下げる", .down).disabled(!s.power || s.mode == .blow)
                    button("plus", "温度を上げる", .up).disabled(!s.power || s.mode == .blow)
                }
                section("運転") {
                    HStack(spacing: 8) {
                        ForEach(Mode.allCases, id: \.self) { m in chip(m.name, on: s.power && s.mode == m, .mode(m)) }
                    }
                    HStack(spacing: 8) {
                        chip("停止", on: !s.power, color: .gray, .off)
                        chip("前回の設定で運転", .on)
                    }
                }
                section("風量") {
                    HStack(spacing: 8) { ForEach([Fan.auto, .quiet, .powerful], id: \.self, content: fan) }
                    HStack(spacing: 8) { ForEach([Fan.one, .two, .three, .four], id: \.self, content: fan) }
                }.disabled(!s.power)
                section("風向") {
                    HStack(spacing: 8) {
                        chip("上下スイング", on: s.power && s.v, .vertical)
                        chip("左右スイング", on: s.power && s.h, .horizontal)
                    }
                }.disabled(!s.power)
            }
            .padding(20)
        }
        .task(id: phase) {  // 開いたときと、表示している間は5秒ごとに Mac の操作を反映する
            while phase == .active, !Task.isCancelled {
                if remote.pending == 0 { await remote.sync() }
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .task(id: phase == .active ? remote.meter : nil) {  // 室温は開いたときと、表示している間は1分ごとに読む
            guard phase == .active else { return meter.stop() }
            meter.start(remote.meter)
            while !Task.isCancelled {
                meter.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .sensoryFeedback(.success, trigger: remote.sentCount)
        .sensoryFeedback(trigger: remote.error) { _, e in e == nil ? nil : .error }
    }

    private var header: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 2) {
                Text(s.power ? s.mode.name : "停止中").font(.title3.bold()).foregroundStyle(s.power ? tint : .secondary)
                Text(s.tempText).font(.system(size: 84, weight: .light, design: .rounded)).monospacedDigit()
                    .opacity(s.power ? 1 : 0.35)
                Text(remote.pending > 0 ? "送信中…" : origin).font(.footnote).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity)
            Button(action: openSettings) { Image(systemName: "gearshape").font(.title3).frame(width: 44, height: 44) }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("設定")
        }
    }
    private var origin: String {
        let unsynced = remote.server != nil && (remote.saved.unsynced || !remote.reachable)
        return (unsynced ? "未同期・" : "") + (remote.saved.origin() ?? "最後にこのiPhoneから送った設定")
    }
    private func section<V: View>(_ title: String, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.footnote).foregroundStyle(.secondary); content()
        }
    }
    private func fan(_ f: Fan) -> some View {
        chip(f.name, on: s.power && s.realFan == f, .fan(f)).disabled(!s.allows(f))
    }
    private func button(_ icon: String, _ name: String, _ c: Command) -> some View {
        Button { remote.run(c) } label: { Image(systemName: icon).font(.title.weight(.medium)) }
            .buttonStyle(Tile(height: 72)).accessibilityLabel(name)
    }
    private func chip(_ title: String, on: Bool = false, color: Color? = nil, _ c: Command) -> some View {
        Button { remote.run(c) } label: { Text(title).font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7) }
            .buttonStyle(Tile(fill: on ? color ?? tint : nil)).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// 室温と湿度の帯。読めないときは理由を出す
struct RoomView: View {
    let reading: Reading?, status: Meter.Status
    @Environment(\.openURL) private var openURL

    var body: some View {
        content.lineLimit(1).minimumScaleFactor(0.6).monospacedDigit()
            .padding(.horizontal, 12).padding(.vertical, 12).frame(maxWidth: .infinity)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
    }
    @ViewBuilder private var content: some View {
        if let r = reading {
            HStack(spacing: 14) {
                Label(String(format: "室温 %.1f°", r.temp), systemImage: "thermometer.medium")
                Label("湿度 \(r.humidity)%", systemImage: "humidity")
                Text(r.at, format: .dateTime.hour().minute()).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityLabel("\(r.at.formatted(.dateTime.hour().minute()))の値")
            }
        } else if status == .denied {
            Button(action: openPermission) { Label(status.rawValue, systemImage: "gearshape").font(.callout) }
                .accessibilityHint("iPhoneの設定を開きます")
        } else {
            Text(status.rawValue).font(.callout).foregroundStyle(.secondary)
        }
    }
    private func openPermission() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        #endif
    }
}

private struct Tile: ButtonStyle {
    var fill: Color?, height: CGFloat = 52
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: height)
            .foregroundStyle(fill == nil ? Color.primary : .white)
            .background(fill ?? Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.35 : c.isPressed ? 0.6 : 1)
    }
}

/// 鍵の登録。QR コードから開いたときも、内容を見て「接続して保存」を押すまでは何も変えない
struct SetupView: View {
    @ObservedObject var remote: Remote
    let canClose: Bool
    private let server: SyncServer?, meter: String
    @Environment(\.dismiss) private var dismiss
    @State private var id: String
    @State private var key: String
    @State private var host: String
    @State private var busy = false
    @State private var error: String?

    init(remote: Remote, link: SetupLink?, canClose: Bool) {
        self.remote = remote; self.canClose = canClose; server = link?.server
        meter = link.map(\.meter) ?? remote.meter  // 手で入力し直すときは、今の指定のまま
        _id = State(initialValue: link?.device.id ?? remote.device?.id ?? "")
        _key = State(initialValue: link?.device.key ?? remote.device?.key ?? "")
        _host = State(initialValue: link?.host ?? Store.host ?? "")
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Macで show_ios_qr.py を実行し、表示されたQRコードをiPhoneのカメラで読み取ると、下の欄が自動で入ります。")
                        .font(.callout)
                }
                Section {
                    field("リモコン本体のID", $id)
                    SecureField("鍵 (local key)", text: $key)
                    field("IPアドレス (空欄なら自動で探す)", $host)
                } footer: { Text("鍵はこのiPhoneのキーチェーンだけに保存します。") }
                Section {
                    LabeledContent("Macとの設定の共有", value: server != nil ? "保存すると始まります" : remote.server != nil ? "オン" : "オフ")
                }
                Section {
                    Button { connect() } label: {
                        HStack { Text(busy ? "接続を確認しています…" : "接続して保存"); if busy { Spacer(); ProgressView() } }
                    }.disabled(busy || id.isEmpty || key.isEmpty)
                    if let error { Text(error).font(.callout).foregroundStyle(.red) }
                }
            }
            .navigationTitle("リモコンの登録")
            .toolbar { if canClose { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } } }
        }
    }
    private func field(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text).autocorrectionDisabled()
        #if os(iOS)
            .textInputAutocapitalization(.never).keyboardType(.asciiCapable)
        #endif
    }
    private func connect() {
        busy = true; error = nil
        func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        Task {
            do { try await remote.register(TuyaDevice(id: trim(id), key: trim(key)), host: trim(host), meter: meter, server: server); dismiss() }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}
