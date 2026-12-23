import Foundation

enum NicoFetch {
    static func load(_ input: String) async throws -> [Comment] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = String(trimmed.components(separatedBy: "/").last?.components(separatedBy: "?").first ?? "")
        guard id.range(of: #"^(sm|so|nm)[0-9]+$"#, options: .regularExpression) != nil else { throw err("動画URLまたはIDが無効です") }
        let track = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10)) + "_" + String(Int(Date().timeIntervalSince1970 * 1000))
        var parts = URLComponents(string: "https://www.nicovideo.jp/api/watch/v3_guest/" + id)!
        parts.queryItems = [URLQueryItem(name: "actionTrackId", value: track)]
        var req = URLRequest(url: parts.url!)
        req.setValue("6", forHTTPHeaderField: "X-Frontend-Id")
        req.setValue("0", forHTTPHeaderField: "X-Frontend-Version")
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = root["data"] as? [String: Any],
              let comment = info["comment"] as? [String: Any],
              let nv = comment["nvComment"] as? [String: Any],
              let params = nv["params"] as? [String: Any],
              let key = nv["threadKey"] as? String,
              let server = nv["server"] as? String,
              let base = URL(string: server), base.scheme == "https",
              let host = base.host, host.hasSuffix(".nicovideo.jp") else { throw err("動画情報を取得できません。公開動画か確認してください。") }
        var post = URLRequest(url: base.appendingPathComponent("v1/threads"))
        post.httpMethod = "POST"
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.setValue("6", forHTTPHeaderField: "X-Frontend-Id")
        post.setValue("0", forHTTPHeaderField: "X-Frontend-Version")
        post.httpBody = try JSONSerialization.data(withJSONObject: ["params": params, "threadKey": key, "additionals": [:]] as [String: Any])
        let (bytes, resp) = try await URLSession.shared.data(for: post)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let payload = obj["data"] as? [String: Any],
              let threads = payload["threads"] as? [[String: Any]] else { throw err("コメント取得に失敗しました") }
        return threads.flatMap { $0["comments"] as? [[String: Any]] ?? [] }.compactMap { c in
            guard let body = c["body"] as? String, let ms = c["vposMs"] as? NSNumber else { return nil }
            return Comment(text: body, start: ms.doubleValue / 1000, commands: c["commands"] as? [String])
        }
    }
    static func err(_ text: String) -> NSError { NSError(domain: "NicoFetch", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }
}
