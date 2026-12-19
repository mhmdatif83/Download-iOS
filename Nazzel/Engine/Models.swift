import Foundation

enum JobStatus: String, Codable {
    case queued, downloading, processing, paused, completed, failed
}

/// One download in the queue. Saved to disk as JSON, so it survives the app closing.
struct Job: Identifiable, Codable, Equatable {
    var id: String
    var url: String
    /// Position inside a list (an Instagram carousel), when the link is the list.
    var item: Int?
    /// Which quality to take: an option key from the probe ("h1080", "audio",
    /// "file") or a rule ("best", "h720") for playlist items.
    var choice: String
    var title: String
    var host: String
    var thumbnail: String?
    var kind: String
    var label: String?
    var status: JobStatus
    var downloaded: Int64 = 0
    var total: Int64?
    var speed: Double?
    var eta: Double?
    /// The finished file's name inside Documents.
    var fileName: String?
    var error: String?
    var errorCode: String?
    var createdAt: Date
    var finishedAt: Date?

    var isRunning: Bool { status == .downloading || status == .processing }
    var fileURL: URL? { fileName.map { AppPaths.shared.documents.appendingPathComponent($0) } }
    var isVideoFile: Bool {
        guard let ext = fileURL?.pathExtension.lowercased() else { return false }
        return ["mp4", "m4v", "mov"].contains(ext)
    }
    var progress: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, max(0, Double(downloaded) / Double(total)))
    }
}

struct FormatOption: Identifiable, Hashable {
    var key: String
    var label: String
    var kind: String
    var height: Int?
    var size: Int64?
    var merge: Bool
    var extractAudio: Bool
    var id: String { key }

    init(_ d: [String: Any]) {
        key = d.string("key") ?? "best"
        label = d.string("label") ?? key
        kind = d.string("kind") ?? "video"
        height = d.int64("height").map(Int.init)
        size = d.int64("size")
        merge = d.bool("merge")
        extractAudio = d.bool("extract_audio")
    }
}

struct VideoProbe {
    var url: String
    var title: String
    var uploader: String?
    var duration: Double?
    var thumbnail: String?
    var host: String
    var direct: Bool
    var options: [FormatOption]

    init(url: String, _ d: [String: Any]) {
        self.url = d.string("webpage_url") ?? url
        title = d.string("title") ?? url
        uploader = d.string("uploader")
        duration = d.double("duration")
        thumbnail = d.string("thumbnail")
        host = d.string("host") ?? URL(string: url)?.host ?? ""
        direct = d.bool("direct")
        options = ((d["options"] as? [[String: Any]]) ?? []).map(FormatOption.init)
    }
}

struct PlaylistEntry: Identifiable, Hashable {
    var url: String?
    var item: Int
    var title: String
    var duration: Double?
    var thumbnail: String?
    var id: Int { item }
}

struct PlaylistProbe {
    var url: String
    var title: String
    var uploader: String?
    var count: Int
    var host: String
    var entries: [PlaylistEntry]

    init(url: String, _ d: [String: Any]) {
        self.url = url
        title = d.string("title") ?? "Playlist"
        uploader = d.string("uploader")
        host = d.string("host") ?? URL(string: url)?.host ?? ""
        let list = (d["entries"] as? [[String: Any]]) ?? []
        entries = list.enumerated().map { index, e in
            PlaylistEntry(
                url: e.string("url"),
                item: e.int64("item").map(Int.init) ?? index + 1,
                title: e.string("title") ?? "#\(index + 1)",
                duration: e.double("duration"),
                thumbnail: e.string("thumbnail"))
        }
        count = d.int64("count").map(Int.init) ?? entries.count
    }
}

enum Probe: Identifiable {
    case video(VideoProbe)
    case playlist(PlaylistProbe)

    var id: String {
        switch self {
        case .video(let v): return "v:" + v.url
        case .playlist(let p): return "p:" + p.url
        }
    }
}
