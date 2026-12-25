import AppIntents

/// アクションボタン・ショートカット・Siri からアプリを開く
struct OpenAppIntent: AppIntent {
    static let title: LocalizedStringResource = "リモコンを開く"
    static let description = IntentDescription("SmartHomeを開いて、リモコンの画面を表示します。")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult { .result() }
}

/// ここに書いたものは、利用者がショートカットを作らなくてもアクションボタンの設定に出る
struct SmartHomeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenAppIntent(), phrases: ["\(.applicationName)を開く", "\(.applicationName)のリモコンを開く"],
                    shortTitle: "リモコンを開く", systemImageName: "house.fill")
    }
}
