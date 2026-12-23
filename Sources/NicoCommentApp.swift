import SwiftUI
import AVKit
import AVFoundation
import UniformTypeIdentifiers
import QuartzCore

struct Comment: Codable {
    let text: String
    let start: Double
    var commands: [String]? = nil
}
@main struct NicoCommentApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}
struct ContentView: View {
    @State private var watchURL = ""
    @State private var video: URL?
    @State private var comments: [Comment] = []
    @State private var importing = false
    @State private var importingJSON = false
    @State private var busy = false
    @State private var message = ""
    @State private var output: URL?
    @State private var session: AVAssetExportSession?
    var body: some View {
        NavigationStack {
            Form {
                Section("ニコニコ動画") {
                    TextField("動画URLまたは sm番号", text: $watchURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("動画とコメントを自動取得") {
                        busy = true; message = ""; comments = []; output = nil
                        Task { @MainActor in
                            do { comments = try await NicoFetch.load(watchURL); message = "コメント取得完了: \\(comments.count)件" }
                            catch { message = error.localizedDescription }
                            busy = false
                        }
                    }.disabled(watchURL.isEmpty || busy)
                }
                Section("入力") {
                    Button("動画を選択") { importing = true }
                    Text(video?.lastPathComponent ?? "未選択")
                    Button("コメントJSONを選択") { importingJSON = true }
                    Text("コメント数: \(comments.count)")
                }
                Section("書き出し") {
                    Button("コメントを焼き込んでMP4出力") { export() }
                        .disabled(video == nil || comments.isEmpty || busy)
                    if busy { ProgressView("書き出し中") }
                    if let output { ShareLink("完成したMP4を共有", item: output) }
                    Text(message)
                }
                Section("JSON形式") {
                    Text("[{\"text\":\"こんにちは\",\"start\":1.0}]")
                        .font(.caption.monospaced())
                    Text("start は動画開始からの秒数です。")
                }
            }
            .navigationTitle("NicoComment")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.movie]) { result in
                do { video = try copyFile(result.get()); output = nil }
                catch { message = error.localizedDescription }
            }
            .fileImporter(isPresented: $importingJSON, allowedContentTypes: [.json]) { result in
                do {
                    let url = try result.get()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let decoded = try JSONDecoder().decode([Comment].self, from: Data(contentsOf: url))
                    comments = decoded.filter { $0.start.isFinite && $0.start >= 0 && !$0.text.isEmpty }
                    output = nil
                } catch { message = error.localizedDescription }
            }
        }
    }
    func copyFile(_ url: URL) throws -> URL {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + url.pathExtension)
        try FileManager.default.copyItem(at: url, to: dest)
        return dest
    }
    @MainActor func export() {
        guard let video else { return }
        busy = true; output = nil; message = ""
        Task {
            do {
                let asset = AVURLAsset(url: video)
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    throw NSError(domain: "NicoComment", code: 1, userInfo: [NSLocalizedDescriptionKey: "映像トラックがありません"])
                }
                let size = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                let bounds = CGRect(origin: .zero, size: size).applying(transform).standardized
                let w = abs(bounds.width), h = abs(bounds.height)
                let duration = try await asset.load(.duration)
                let seconds = duration.seconds
                guard w > 0, h > 0, seconds.isFinite, seconds > 0 else { throw NSError(domain: "NicoComment", code: 2) }
                let composition = AVMutableVideoComposition()
                composition.renderSize = CGSize(width: w, height: h)
                let fps = try await track.load(.nominalFrameRate)
                composition.frameDuration = CMTime(value: 1, timescale: Int32(max(1, min(60, fps.rounded()))))
                let instruction = AVMutableVideoCompositionInstruction()
                instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
                let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
                layerInstruction.setTransform(transform.concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)), at: .zero)
                instruction.layerInstructions = [layerInstruction]
                composition.instructions = [instruction]
                let root = CALayer()
                root.frame = CGRect(x: 0, y: 0, width: w, height: h)
                let videoLayer = CALayer()
                videoLayer.frame = root.bounds
                root.addSublayer(videoLayer)
                let font = max(18, h * 0.045)
                let lanes = max(1, Int(h / (font * 1.5)))
                for (i, c) in comments.enumerated() where c.start < seconds {
                    let commands = c.commands ?? []
                    let palette: [String: UIColor] = ["white": .white, "red": .red, "pink": .systemPink, "orange": .orange, "yellow": .yellow, "green": .green, "cyan": .cyan, "blue": .blue, "purple": .purple, "black": .black]
                    let color = commands.compactMap { palette[$0.lowercased()] }.first ?? .white
                    let layer = CATextLayer()
                    layer.string = NSAttributedString(string: c.text, attributes: [
                        .font: UIFont.boldSystemFont(ofSize: font),
                        .foregroundColor: color,
                        .strokeColor: UIColor.black,
                        .strokeWidth: -3
                    ])
                    layer.contentsScale = 1
                    layer.alignmentMode = .left
                    layer.isWrapped = false
                    let width = max(font * 2, (c.text as NSString).size(withAttributes: [.font: UIFont.boldSystemFont(ofSize: font)]).width + font)
                    let fixed = commands.contains("ue") || commands.contains("shita")
                    let y = commands.contains("shita") ? 0 : (commands.contains("ue") ? h - font * 1.5 : h - CGFloat(i % lanes + 1) * font * 1.4)
                    layer.frame = CGRect(x: w, y: y, width: width, height: font * 1.5)
                    let animation = CABasicAnimation(keyPath: "position.x")
                    animation.fromValue = fixed ? w / 2 : w + width / 2
                    animation.toValue = fixed ? w / 2 : -width / 2
                    animation.beginTime = AVCoreAnimationBeginTimeAtZero + c.start
                    animation.duration = 4
                    animation.fillMode = .both
                    animation.isRemovedOnCompletion = false
                    layer.add(animation, forKey: "scroll")
                    if fixed {
                        layer.opacity = 0
                        let visible = CABasicAnimation(keyPath: "opacity")
                        visible.fromValue = 1
                        visible.toValue = 1
                        visible.beginTime = AVCoreAnimationBeginTimeAtZero + c.start
                        visible.duration = 4
                        visible.fillMode = .removed
                        layer.add(visible, forKey: "visible")
                    }
                    root.addSublayer(layer)
                }
                composition.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: root)
                guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else {
                    throw NSError(domain: "NicoComment", code: 3)
                }
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
                exporter.outputURL = dest
                exporter.outputFileType = .mp4
                exporter.videoComposition = composition
                session = exporter
                await exporter.export()
                if exporter.status == .completed { output = dest; message = "完了" }
                else { message = exporter.error?.localizedDescription ?? "書き出し失敗" }
            } catch { message = error.localizedDescription }
            busy = false
        }
    }
}
