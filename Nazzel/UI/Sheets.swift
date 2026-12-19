import SwiftUI

/// A video link: pick the quality, or sound only.
struct FormatSheet: View {
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    let video: VideoProbe
    let onAdded: (Notice) -> Void
    @State private var selected: String = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        if let thumb = video.thumbnail, let url = URL(string: thumb) {
                            AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.nzPanel2 }
                                .frame(width: 112, height: 63)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(video.title).font(.nz(15, .semibold)).lineLimit(3)
                            Text([video.uploader, Format.duration(video.duration), video.host].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.nz(12.5)).foregroundStyle(Color.nzMuted)
                        }
                    }
                }
                Section(t("الجودة", "Quality")) {
                    ForEach(video.options) { option in
                        Button {
                            selected = option.key
                        } label: {
                            HStack {
                                Image(systemName: option.kind == "audio" ? "music.note" : "film")
                                    .foregroundStyle(Color.nzAccent)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.kind == "audio" ? t("صوت بس (M4A)", "Audio only (M4A)") : option.label)
                                        .font(.nz(15, .semibold))
                                    if option.kind == "video" {
                                        Text(option.merge ? t("MP4 · صورة وصوت بيتجمّعوا على الآيفون", "MP4 · picture and sound joined on the iPhone") : "MP4")
                                            .font(.nz(12)).foregroundStyle(Color.nzMuted)
                                    }
                                }
                                Spacer()
                                if let size = option.size { Text("~" + Format.bytes(size)).font(.nz(13)).foregroundStyle(Color.nzMuted) }
                                Image(systemName: selected == option.key ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(selected == option.key ? Color.nzAccent : Color.nzMuted)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle(t("نزّل الفيديو", "Download video"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(t("إلغاء", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("نزّل", "Download")) { add() }.bold().disabled(selected.isEmpty)
                }
            }
            .onAppear { if selected.isEmpty { selected = video.options.first?.key ?? "" } }
        }
        .presentationDetents([.medium, .large])
    }

    private func add() {
        guard let option = video.options.first(where: { $0.key == selected }) else { return }
        let added = manager.add(url: video.url, choice: option.key, title: video.title, host: video.host,
                                thumbnail: video.thumbnail, kind: option.kind, label: option.kind == "audio" ? "M4A" : option.label)
        onAdded(added ? Notice(text: t("اتضاف: ", "Added: ") + video.title, isError: false)
                      : Notice(text: t("ده في القائمة بالفعل.", "That is already in the queue."), isError: true))
        dismiss()
    }
}

/// A playlist, channel or multi-video post: choose the items and one quality rule.
struct PlaylistSheet: View {
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    let playlist: PlaylistProbe
    let onAdded: (Notice) -> Void
    @State private var chosen: Set<Int> = []
    @State private var quality = "best"

    private let qualities: [(String, String, String)] = [
        ("best", "أعلى جودة", "Best"), ("h1080", "1080p", "1080p"), ("h720", "720p", "720p"),
        ("h480", "480p", "480p"), ("audio", "صوت بس", "Audio")
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(playlist.title).font(.nz(16, .bold))
                        Text(t("\(playlist.count) فيديو", "\(playlist.count) videos") + (playlist.uploader.map { " · " + $0 } ?? ""))
                            .font(.nz(13)).foregroundStyle(Color.nzMuted)
                    }
                    Picker(t("الجودة", "Quality"), selection: $quality) {
                        ForEach(qualities, id: \.0) { q in Text(t(q.1, q.2)).tag(q.0) }
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    HStack {
                        Button(t("اختار الكل", "Select all")) { chosen = Set(playlist.entries.map(\.item)) }
                        Spacer()
                        Button(t("شيل الكل", "Select none")) { chosen = [] }
                    }
                    .font(.nz(14))
                    ForEach(playlist.entries) { entry in
                        Button {
                            if chosen.contains(entry.item) { chosen.remove(entry.item) } else { chosen.insert(entry.item) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: chosen.contains(entry.item) ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(chosen.contains(entry.item) ? Color.nzAccent : Color.nzMuted)
                                Text(entry.title).font(.nz(14)).lineLimit(2)
                                Spacer()
                                Text(Format.duration(entry.duration)).font(.nz(12)).foregroundStyle(Color.nzMuted)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle(t("قايمة", "Playlist"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(t("إلغاء", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("أضف \(chosen.count)", "Add \(chosen.count)")) { add() }.bold().disabled(chosen.isEmpty)
                }
            }
            .onAppear { chosen = Set(playlist.entries.map(\.item)) }
        }
    }

    private func add() {
        var added = 0
        let label = qualities.first { $0.0 == quality }.map { t($0.1, $0.2) }
        for entry in playlist.entries where chosen.contains(entry.item) {
            let ok = manager.add(url: entry.url ?? playlist.url, item: entry.url == nil ? entry.item : nil, choice: quality,
                                 title: entry.title, host: playlist.host, thumbnail: entry.thumbnail,
                                 kind: quality == "audio" ? "audio" : "video", label: label)
            if ok { added += 1 }
        }
        onAdded(Notice(text: t("اتضاف \(added) فيديو.", "\(added) videos queued."), isError: false))
        dismiss()
    }
}
