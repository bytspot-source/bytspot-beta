import AVFoundation
import Combine
import PhotosUI
import UIKit
import SwiftUI
import UniformTypeIdentifiers

final class NativeMotionClip {
    let url: URL
    let duration: Double
    let data: Data

    private init(url: URL, duration: Double, data: Data) {
        self.url = url
        self.duration = duration
        self.data = data
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    static func prepare(_ source: URL) async throws -> NativeMotionClip {
        defer { try? FileManager.default.removeItem(at: source) }
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard (5...15).contains(duration) else {
            throw NativePartyStudioError.validation("Choose a video between 5 and 15 seconds long.")
        }
        for preset in [AVAssetExportPreset1280x720, AVAssetExportPreset960x540, AVAssetExportPresetMediumQuality] {
            try Task.checkCancellation()
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            session.outputURL = url
            session.outputFileType = .mp4
            session.shouldOptimizeForNetworkUse = true
            session.metadataItemFilter = .forSharing()
            await session.export()
            if session.status == .completed, let data = try? Data(contentsOf: url), data.count <= 7_500_000 {
                return NativeMotionClip(url: url, duration: duration, data: data)
            }
            try? FileManager.default.removeItem(at: url)
        }
        throw NativePartyStudioError.validation("Couldn’t prepare this Motion Cover. Try a shorter video.")
    }

    func frame(at seconds: Double) async throws -> UIImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let time = CMTime(seconds: min(seconds, duration - 0.1), preferredTimescale: 600)
        return UIImage(cgImage: try generator.copyCGImage(at: time, actualTime: nil))
    }
}

struct NativeMotionPicker: UIViewControllerRepresentable {
    let completion: (NSItemProvider?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .videos
        configuration.selectionLimit = 1
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let completion: (NSItemProvider?) -> Void
        init(_ completion: @escaping (NSItemProvider?) -> Void) { self.completion = completion }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            completion(results.first?.itemProvider)
        }
    }

    static func copyMovie(_ provider: NSItemProvider) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _ in
                guard let url else {
                    continuation.resume(throwing: NativePartyStudioError.validation("Couldn’t read this video. Try another one."))
                    return
                }
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
                do {
                    try FileManager.default.copyItem(at: url, to: copy)
                    continuation.resume(returning: copy)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}

struct NativeMotionCover: View {
    let url: URL?
    var detail = false
    @Environment(\.nativeTabIsActive) private var tabActive
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var muted = true
    @State private var paused = false

    var body: some View {
        GeometryReader { geometry in
            let frame = geometry.frame(in: .global)
            let visible = frame.intersection(UIScreen.main.bounds)
            if let url, url.isFileURL || url.scheme?.lowercased() == "https",
               tabActive, scenePhase == .active, !reduceMotion, !lowPower,
               !visible.isEmpty, visible.height >= frame.height / 2, visible.width >= frame.width / 2 {
                ZStack(alignment: .bottomTrailing) {
                    Loop(url: url, muted: muted, paused: paused, fit: detail)
                        .id(url).allowsHitTesting(false).accessibilityHidden(true)
                    if detail {
                        HStack(spacing: 0) {
                            Button { paused.toggle() } label: {
                                Image(systemName: paused ? "play.fill" : "pause.fill").frame(width: 44, height: 44)
                            }.accessibilityLabel(paused ? "Play Motion Cover" : "Pause Motion Cover")
                            Button { muted.toggle() } label: {
                                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 44, height: 44)
                            }.accessibilityLabel(muted ? "Unmute Motion Cover" : "Mute Motion Cover")
                        }
                        .buttonStyle(.plain).foregroundColor(.white).background(Color.black.opacity(0.65), in: Capsule()).padding(10)
                    }
                }
                .onDisappear { muted = true }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    private struct Loop: UIViewRepresentable {
        let url: URL
        let muted: Bool
        let paused: Bool
        let fit: Bool

        final class Surface: UIView {
            override class var layerClass: AnyClass { AVPlayerLayer.self }
            let player = AVQueuePlayer()
            var looper: AVPlayerLooper?
            var observation: NSKeyValueObservation?
        }

        func makeUIView(context: Context) -> Surface {
            let view = Surface()
            let layer = view.layer as! AVPlayerLayer
            layer.videoGravity = fit ? .resizeAspect : .resizeAspectFill
            layer.player = view.player
            view.alpha = 0
            view.observation = layer.observe(\.isReadyForDisplay, options: [.new]) { [weak view] layer, _ in
                guard layer.isReadyForDisplay else { return }
                DispatchQueue.main.async { view?.alpha = 1 }
            }
            view.looper = AVPlayerLooper(player: view.player, templateItem: AVPlayerItem(url: url))
            return view
        }
        func updateUIView(_ view: Surface, context: Context) {
            view.player.isMuted = muted
            if paused { view.player.pause() }
            else if view.player.timeControlStatus == .paused { view.player.play() }
        }
        static func dismantleUIView(_ view: Surface, coordinator: ()) {
            view.player.pause()
            view.looper?.disableLooping()
            view.player.removeAllItems()
        }
    }
}
