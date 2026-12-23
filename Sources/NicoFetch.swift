import Foundation
import AVFoundation

enum NicoFetch {
    static func load(_ input: String, log: @escaping @MainActor (String) -> Void = { _ in }) async throws -> [Comment] {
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
        await log("視聴情報 HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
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
        await log("コメント API HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let payload = obj["data"] as? [String: Any],
              let threads = payload["threads"] as? [[String: Any]] else { throw err("コメント取得に失敗しました") }
        return threads.flatMap { $0["comments"] as? [[String: Any]] ?? [] }.compactMap { c in
            guard let body = c["body"] as? String, let ms = c["vposMs"] as? NSNumber else { return nil }
            return Comment(text: body, start: ms.doubleValue / 1000, commands: c["commands"] as? [String])
        }
    }
    static func download(_ input: String, log: @escaping @MainActor (String) -> Void = { _ in }) async throws -> URL {
        let id = String(input.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "/").last?.components(separatedBy: "?").first ?? "")
        guard id.range(of: #"^(sm|so|nm)[0-9]+$"#, options: .regularExpression) != nil else { throw err("無効な動画ID") }
        let track = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10)) + "_" + String(Int(Date().timeIntervalSince1970 * 1000))
        var watch = URLComponents(string: "https://www.nicovideo.jp/api/watch/v3_guest/" + id)!
        watch.queryItems = [URLQueryItem(name: "actionTrackId", value: track)]
        var req = URLRequest(url: watch.url!)
        req.setValue("6", forHTTPHeaderField: "X-Frontend-Id")
        req.setValue("0", forHTTPHeaderField: "X-Frontend-Version")
        let (data, watchResponse) = try await URLSession.shared.data(for: req)
        await log("動画情報 HTTP \((watchResponse as? HTTPURLResponse)?.statusCode ?? 0)")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = root["data"] as? [String: Any],
              let media = info["media"] as? [String: Any],
              let domand = media["domand"] as? [String: Any],
              let key = domand["accessRightKey"] as? String,
              let videos = domand["videos"] as? [[String: Any]],
              let audios = domand["audios"] as? [[String: Any]] else { throw err("動画の取得権限がありません") }
        func best(_ items: [[String: Any]]) -> String? {
            return items.filter { ($0["isAvailable"] as? Bool) == true }.sorted {
                ($0["bitRate"] as? Int ?? 0) > ($1["bitRate"] as? Int ?? 0)
            }.first?["id"] as? String
        }
        guard let v = best(videos), let a = best(audios) else { throw err("再生可能な映像・音声がありません") }
        var endpoint = URLComponents(string: "https://nvapi.nicovideo.jp/v1/watch/" + id + "/access-rights/hls")!
        endpoint.queryItems = [URLQueryItem(name: "actionTrackId", value: track)]
        var post = URLRequest(url: endpoint.url!)
        post.httpMethod = "POST"
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.setValue("6", forHTTPHeaderField: "X-Frontend-Id")
        post.setValue("0", forHTTPHeaderField: "X-Frontend-Version")
        post.setValue("https://www.nicovideo.jp", forHTTPHeaderField: "X-Request-With")
        post.setValue(key, forHTTPHeaderField: "X-Access-Right-Key")
        post.httpBody = try JSONSerialization.data(withJSONObject: ["outputs": [[v, a]]])
        let (bytes, response) = try await URLSession.shared.data(for: post)
        await log("配信取得 HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        guard (response as? HTTPURLResponse)?.statusCode == 201,
              let obj = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let payload = obj["data"] as? [String: Any],
              let urlString = payload["contentUrl"] as? String,
              let url = URL(string: urlString), url.scheme == "https" else { throw err("動画ストリームを取得できません") }
        await log("ストリーム保存開始")
        let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: HTTPCookieStorage.shared.cookies ?? []])
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { throw err("動画の保存を開始できません") }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        exporter.outputURL = dest
        exporter.outputFileType = .mp4
        let progress = Task { @MainActor in
            var last = -1
            while !Task.isCancelled {
                let percent = Int(exporter.progress * 100)
                if percent != last { await log("動画保存 \(percent)%"); last = percent }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        await exporter.export()
        progress.cancel()
        guard exporter.status == .completed else { throw exporter.error ?? err("動画の取得に失敗しました") }
        return dest
    }
    static func err(_ text: String) -> NSError { NSError(domain: "NicoFetch", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }
}
