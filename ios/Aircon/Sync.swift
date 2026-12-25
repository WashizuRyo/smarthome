import Foundation

// Mac との設定の共有。操作した時刻が新しい方を、設定全体として採用する (共有先は ios/cloudflare/state.js)

/// 共有先とやり取りする形
struct SharedRecord: Codable, Equatable {
    var state: ACState, at: Int, by: String  // at はミリ秒、by は mac か iphone
}

/// この iPhone に保存する設定
struct SavedState: Codable, Equatable {
    var state = ACState(), at: Int?, by: String?
    var unsynced = false  // まだ共有できていない操作がある

    mutating func operated(_ new: ACState, sharing: Bool, now: Int = Int(Date().timeIntervalSince1970 * 1000)) {
        self = SavedState(state: new, at: max(now, (at ?? 0) + 1), by: "iphone", unsynced: sharing)
    }
    var record: SharedRecord? {
        guard unsynced, let at, let by else { return nil }
        return SharedRecord(state: state, at: at, by: by)
    }
    func adopting(_ r: SharedRecord?) -> SavedState {
        r.map { SavedState(state: $0.state, at: $0.at, by: $0.by) } ?? self
    }
    /// 「Macから 18:05」
    func origin(now: Date = Date()) -> String? {
        guard let at else { return nil }
        let date = Date(timeIntervalSince1970: Double(at) / 1000), f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = Calendar.current.isDate(date, inSameDayAs: now) ? "H:mm" : "M/d H:mm"
        return "\(by == "mac" ? "Mac" : "iPhone")から \(f.string(from: date))"
    }
}

struct SyncServer: Codable, Equatable {
    var url: String, token: String

    var isValid: Bool { URL(string: url)?.scheme == "https" && !token.isEmpty }

    /// 未共有の操作があれば送り、共有されている設定に合わせたものを返す
    func synced(_ saved: SavedState, timeout: Double) async throws -> SavedState {
        guard let target = URL(string: url + "/state") else { throw Failure("共有先のURLが正しくありません") }
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = timeout; c.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: c)
        defer { session.finishTasksAndInvalidate() }
        var q = URLRequest(url: target)
        q.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let r = saved.record { q.httpMethod = "PUT"; q.httpBody = try JSONEncoder().encode(r) }
        let (data, response) = try await session.data(for: q)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("共有先が受け付けませんでした") }
        return saved.adopting(try JSONDecoder().decode(SharedRecord?.self, from: data))
    }
}
