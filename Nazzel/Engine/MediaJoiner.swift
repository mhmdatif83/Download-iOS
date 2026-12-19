import AVFoundation
import Foundation

/// What ffmpeg does on the desktop, done with AVFoundation: put a picture-only
/// MP4 and a sound-only M4A into one MP4 without re-encoding, or take the sound
/// out of a video.
enum MediaJoiner {
    struct JoinError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func merge(video: URL, audio: URL, to output: URL) async throws {
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audio)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first else {
            throw JoinError(message: "The video part has no picture.")
        }
        let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first
        let videoDuration = try await videoAsset.load(.duration)

        let composition = AVMutableComposition()
        guard let compositionVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw JoinError(message: "Could not prepare the video track.")
        }
        try compositionVideo.insertTimeRange(CMTimeRange(start: .zero, duration: videoDuration), of: videoTrack, at: .zero)
        compositionVideo.preferredTransform = try await videoTrack.load(.preferredTransform)

        if let audioTrack,
           let compositionAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let audioDuration = try await audioAsset.load(.duration)
            let length = CMTimeMinimum(videoDuration, audioDuration)
            try compositionAudio.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: audioTrack, at: .zero)
        }
        try await export(composition, preset: AVAssetExportPresetPassthrough, type: .mp4, to: output)
    }

    static func extractAudio(from source: URL, to output: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw JoinError(message: "This video has no sound to keep.")
        }
        let duration = try await asset.load(.duration)
        let composition = AVMutableComposition()
        guard let compositionAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw JoinError(message: "Could not prepare the audio track.")
        }
        try compositionAudio.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
        try await export(composition, preset: AVAssetExportPresetAppleM4A, type: .m4a, to: output)
    }

    private static func export(_ asset: AVAsset, preset: String, type: AVFileType, to output: URL) async throws {
        try? FileManager.default.removeItem(at: output)
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw JoinError(message: "This format cannot be saved on iPhone.")
        }
        session.outputURL = output
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { continuation.resume() }
        }
        if session.status != .completed {
            try? FileManager.default.removeItem(at: output)
            throw JoinError(message: session.error?.localizedDescription ?? "Joining the picture and sound failed.")
        }
    }
}

/// Turns what the engine downloaded into the finished file in Documents.
enum Finisher {
    static func finish(result: [String: Any], job: Job) async throws -> String {
        let files: [(url: URL, role: String)] = ((result["files"] as? [[String: Any]]) ?? []).compactMap { f in
            guard let path = f.string("path") else { return nil }
            return (URL(fileURLWithPath: path), f.string("role") ?? "video")
        }
        guard let first = files.first else { throw MediaJoiner.JoinError(message: "The download produced no file.") }
        let title = result.string("title") ?? job.title
        let documents = AppPaths.shared.documents

        if result.bool("merge"), files.count >= 2 {
            let video = files.first { $0.role == "video" }?.url ?? files[0].url
            let audio = files.first { $0.role == "audio" }?.url ?? files[1].url
            let output = FileNames.unique(in: documents, base: title, ext: "mp4")
            try await MediaJoiner.merge(video: video, audio: audio, to: output)
            return output.lastPathComponent
        }
        if result.bool("extract_audio") {
            let output = FileNames.unique(in: documents, base: title, ext: "m4a")
            try await MediaJoiner.extractAudio(from: first.url, to: output)
            return output.lastPathComponent
        }

        var base = title
        var ext = first.url.pathExtension
        if let name = result.string("name"), !name.isEmpty {
            let named = URL(fileURLWithPath: name)
            base = named.deletingPathExtension().lastPathComponent
            if !named.pathExtension.isEmpty { ext = named.pathExtension }
        }
        if ext.isEmpty || ext == "unknown_video" { ext = "bin" }
        let output = FileNames.unique(in: documents, base: base, ext: ext)
        try FileManager.default.moveItem(at: first.url, to: output)
        return output.lastPathComponent
    }
}

enum FileNames {
    /// A name every filesystem takes, never overwriting a file already there:
    /// "Clip.mp4", then "Clip (1).mp4".
    static func unique(in folder: URL, base raw: String, ext: String) -> URL {
        var base = raw
            .replacingOccurrences(of: "[\\\\/:*?\"<>|\\n\\r\\t]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if base.count > 100 { base = String(base.prefix(100)).trimmingCharacters(in: .whitespaces) }
        if base.isEmpty { base = "download" }
        let fm = FileManager.default
        var candidate = folder.appendingPathComponent("\(base).\(ext)")
        var n = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) (\(n)).\(ext)")
            n += 1
        }
        return candidate
    }
}
