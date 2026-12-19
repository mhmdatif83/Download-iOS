import Photos
import SwiftUI

struct JobRow: View {
    @EnvironmentObject private var manager: DownloadManager
    let job: Job
    @Binding var preview: URL?
    @State private var confirmRemove = false
    @State private var photoMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                thumbnail
                VStack(alignment: .leading, spacing: 3) {
                    Text(job.title)
                        .font(.nz(15, .semibold))
                        .lineLimit(2)
                        .foregroundStyle(Color.nzText)
                    Text(subtitle)
                        .font(.nz(12.5))
                        .foregroundStyle(Color.nzMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                StatusPill(status: job.status)
            }

            if job.status == .downloading || job.status == .paused || job.status == .processing {
                progress
            }

            if job.status == .failed {
                VStack(alignment: .leading, spacing: 4) {
                    Text(ErrorText.describe(code: job.errorCode, raw: job.error))
                        .font(.nz(13))
                    if job.errorCode != nil, job.errorCode != "other", let raw = job.error {
                        Text(raw).font(.system(size: 11)).foregroundStyle(Color.nzMuted).lineLimit(3)
                    }
                }
                .foregroundStyle(Color.nzRed)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.nzRed.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }

            if let photoMessage {
                Text(photoMessage).font(.nz(12.5)).foregroundStyle(Color.nzMuted)
            }

            actions
        }
        .padding(12)
        .panel()
        .confirmationDialog(t("تشيل الملف ده؟", "Remove this download?"), isPresented: $confirmRemove, titleVisibility: .visible) {
            Button(t("امسح الملف كمان", "Delete the file too"), role: .destructive) { manager.remove(job.id, deleteFile: true) }
            Button(t("شيله من القائمة بس", "Only remove it from the list")) { manager.remove(job.id, deleteFile: false) }
            Button(t("إلغاء", "Cancel"), role: .cancel) {}
        }
    }

    private var subtitle: String {
        var parts = [job.host]
        if let label = job.label { parts.append(label) }
        if let total = job.total, total > 0 { parts.append(Format.bytes(total)) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var thumbnail: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Group {
            if let thumb = job.thumbnail, let url = URL(string: thumb) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    kindIcon
                }
            } else {
                kindIcon
            }
        }
        .frame(width: 64, height: 44)
        .clipShape(shape)
    }

    private var kindIcon: some View {
        ZStack {
            Color.nzAccent.opacity(0.12)
            Image(systemName: job.kind == "audio" ? "music.note" : job.kind == "file" ? "doc" : "play.rectangle")
                .foregroundStyle(Color.nzAccent)
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 5) {
            if job.status == .processing {
                ProgressView().progressViewStyle(.linear).tint(Color.nzAccent)
                Text(t("بيجمّع الصورة والصوت…", "Putting picture and sound together…")).font(.nz(12.5)).foregroundStyle(Color.nzMuted)
            } else {
                if let fraction = job.progress {
                    ProgressView(value: fraction).tint(job.status == .paused ? Color.nzGrey : Color.nzAccent)
                } else {
                    ProgressView().progressViewStyle(.linear).tint(Color.nzAccent)
                }
                HStack {
                    Text(progressLabel).environment(\.layoutDirection, .leftToRight)
                    Spacer()
                    if job.status == .downloading {
                        Text([Format.speed(job.speed), Format.eta(job.eta)].filter { !$0.isEmpty }.joined(separator: " · "))
                    }
                }
                .font(.nz(12.5))
                .foregroundStyle(Color.nzMuted)
                .monospacedDigit()
            }
        }
    }

    private var progressLabel: String {
        if job.downloaded == 0 && job.status == .downloading { return t("بيجهّز…", "Starting…") }
        if let total = job.total, total > 0, let fraction = job.progress {
            return "\(Format.bytes(job.downloaded)) / \(Format.bytes(total)) · \(Int(fraction * 100))%"
        }
        return Format.bytes(job.downloaded)
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 8) {
            switch job.status {
            case .queued, .downloading:
                action(t("وقّف مؤقتًا", "Pause"), "pause.fill") { manager.pause(job.id) }
            case .paused:
                action(t("كمّل", "Resume"), "play.fill", main: true) { manager.resume(job.id) }
            case .failed:
                action(t("جرّب تاني", "Retry"), "arrow.clockwise", main: true) { manager.resume(job.id) }
            case .completed:
                if let url = job.fileURL {
                    action(t("شغّل", "Open"), "play.circle", main: true) { preview = url }
                    ShareLink(item: url) {
                        Label(t("شارك", "Share"), systemImage: "square.and.arrow.up")
                            .font(.nz(14))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.nzLine))
                    }
                    .foregroundStyle(Color.nzText)
                    if job.isVideoFile {
                        action(t("الصور", "Photos"), "photo.on.rectangle") { saveToPhotos(url) }
                    }
                }
            case .processing:
                EmptyView()
            }
            Spacer(minLength: 0)
            if job.status != .processing {
                Button {
                    if job.status == .completed { confirmRemove = true } else { manager.remove(job.id) }
                } label: {
                    Image(systemName: "trash").padding(9)
                }
                .foregroundStyle(Color.nzMuted)
                .accessibilityLabel(t("شيل", "Remove"))
            }
        }
    }

    private func action(_ title: String, _ symbol: String, main: Bool = false, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: symbol)
                .font(.nz(14, main ? .bold : .regular))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .foregroundStyle(main ? Color.nzAccent : Color.nzText)
                .background(main ? Color.nzAccent.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(main ? Color.nzAccent.opacity(0.45) : Color.nzLine))
        }
        .buttonStyle(.plain)
    }

    private func saveToPhotos(_ url: URL) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in photoMessage = t("نزّل محتاج إذن الصور من الإعدادات.", "Nazzel needs Photos access in Settings.") }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            } completionHandler: { ok, _ in
                Task { @MainActor in
                    photoMessage = ok ? t("اتحفظ في الصور.", "Saved to Photos.") : t("الصور مارضيتش تاخد الفيديو ده.", "Photos would not take this video.")
                }
            }
        }
    }
}
