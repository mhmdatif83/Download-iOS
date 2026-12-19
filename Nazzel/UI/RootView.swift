import QuickLook
import SwiftUI

enum ListFilter: String, CaseIterable {
    case all, active, done
}

struct Notice: Equatable {
    var text: String
    var isError: Bool
}

struct RootView: View {
    @EnvironmentObject private var manager: DownloadManager
    @AppStorage("lang") private var lang = "ar"

    @State private var input = ""
    @State private var probing = false
    @State private var notice: Notice?
    @State private var probe: Probe?
    @State private var showSettings = false
    @State private var filter = ListFilter.all
    @State private var search = ""
    @State private var preview: URL?
    @FocusState private var inputFocused: Bool

    /// Set from outside (a nazzel:// link or a Shortcut) to start a probe.
    @Binding var incoming: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    addCard
                    if let error = manager.engineError {
                        Text(ErrorText.describe(code: "python", raw: error))
                            .font(.nz(13)).foregroundStyle(Color.nzRed)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    listHeader
                    LazyVStack(spacing: 10) {
                        ForEach(visibleJobs) { job in
                            JobRow(job: job, preview: $preview)
                        }
                    }
                    emptyState
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 30)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.nzBackground.ignoresSafeArea())
            .toolbar { toolbar }
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $probe) { probe in
                switch probe {
                case .video(let video): FormatSheet(video: video) { notice = $0 }
                case .playlist(let list): PlaylistSheet(playlist: list) { notice = $0 }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .quickLookPreview($preview)
        }
        .onChange(of: incoming) { link in
            guard let link else { return }
            incoming = nil
            input = link
            submit()
        }
        .onAppear {
            if let link = incoming {
                incoming = nil
                input = link
                submit()
            }
        }
    }

    // MARK: toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            HStack(spacing: 8) {
                Image("Logo").resizable().frame(width: 30, height: 30).clipShape(RoundedRectangle(cornerRadius: 8))
                Text("نزّل").font(.custom("ArefRuqaa-Regular", size: 24)).foregroundStyle(Color.nzText)
            }
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            Button { showSettings = true } label: { Image(systemName: "gearshape.fill") }
                .tint(Color.nzMuted)
                .accessibilityLabel(t("الإعدادات", "Settings"))
        }
    }

    // MARK: add card

    private var addCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                TextField(t("الصق لينك يوتيوب أو تيك توك أو إنستجرام…", "Paste a YouTube, TikTok, Instagram… link"), text: $input)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($inputFocused)
                    .onSubmit(submit)
                    .environment(\.layoutDirection, .leftToRight)
                    .padding(.horizontal, 12).padding(.vertical, 12)
                    .background(Color.nzPanel2, in: RoundedRectangle(cornerRadius: 13))
                    .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.nzLine))
                PasteButton(payloadType: String.self) { strings in
                    guard let text = strings.first else { return }
                    Task { @MainActor in
                        input = text
                        submit()
                    }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.roundedRectangle(radius: 13))
                .tint(Color.nzAccent)
            }
            Button(action: submit) {
                HStack(spacing: 8) {
                    if probing {
                        ProgressView().tint(.white)
                        Text(t("بيشوف اللينك…", "Reading the link…"))
                    } else {
                        Image(systemName: "arrow.down.to.line")
                        Text(t("نزّل", "Download"))
                    }
                }
                .font(.nz(17, .bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .foregroundStyle(.white)
                .background(LinearGradient(colors: [Color(UIColor(hex: 0x14b88a)), Color(UIColor(hex: 0x0b8563))],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(probing)
            if let notice {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    Text(notice.text).font(.nz(14)).frame(maxWidth: .infinity, alignment: .leading)
                    Button { self.notice = nil } label: { Image(systemName: "xmark") }.foregroundStyle(Color.nzMuted)
                }
                .foregroundStyle(notice.isError ? Color.nzRed : Color.nzGreen)
                .padding(10)
                .background((notice.isError ? Color.nzRed : Color.nzGreen).opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(14)
        .panel()
        .padding(.top, 8)
    }

    private func submit() {
        inputFocused = false
        guard !probing else { return }
        guard let link = extractLink(input) else {
            notice = Notice(text: t("الصق لينك الأول.", "Paste a link first."), isError: true)
            return
        }
        notice = nil
        probing = true
        Task {
            let reply = await PythonEngine.shared.call("probe", ["url": link])
            probing = false
            guard reply.ok else {
                notice = Notice(text: ErrorText.describe(code: reply.string("code"), raw: reply.string("error")), isError: true)
                return
            }
            if reply.string("type") == "playlist" {
                probe = .playlist(PlaylistProbe(url: link, reply))
                input = ""
                return
            }
            let video = VideoProbe(url: link, reply)
            if video.direct || video.options.count == 1, let option = video.options.first {
                let added = manager.add(url: link, choice: option.key, title: video.title, host: video.host,
                                        thumbnail: video.thumbnail, kind: option.kind, label: option.label)
                notice = added ? Notice(text: t("اتضاف: ", "Added: ") + video.title, isError: false)
                               : Notice(text: t("ده في القائمة بالفعل.", "That is already in the queue."), isError: true)
                input = ""
            } else {
                probe = .video(video)
                input = ""
            }
        }
    }

    // MARK: list

    private var visibleJobs: [Job] {
        manager.jobs.filter { job in
            switch filter {
            case .all: break
            case .active: if job.status == .completed { return false }
            case .done: if job.status != .completed { return false }
            }
            return search.trimmingCharacters(in: .whitespaces).isEmpty || matches(job, search)
        }
    }

    private var listHeader: some View {
        let done = manager.jobs.filter { $0.status == .completed }.count
        return VStack(spacing: 10) {
            Picker("", selection: $filter) {
                Text(t("الكل", "All") + count(manager.jobs.count)).tag(ListFilter.all)
                Text(t("شغّال", "In progress") + count(manager.jobs.count - done)).tag(ListFilter.active)
                Text(t("خلص", "Finished") + count(done)).tag(ListFilter.done)
            }
            .pickerStyle(.segmented)
            if !manager.jobs.isEmpty {
                TextField(t("دوّر في اللي نزّلته", "Search downloads"), text: $search)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(Color.nzPanel2, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.nzLine))
            }
        }
    }

    private func count(_ n: Int) -> String { n > 0 ? " \(n)" : "" }

    @ViewBuilder
    private var emptyState: some View {
        if manager.jobs.isEmpty {
            VStack(spacing: 8) {
                Image("MascotSprint").resizable().scaledToFit().frame(width: 190)
                Text(t("مفيش تحميلات لسه", "Nothing downloading yet")).font(.nz(17, .bold))
                Text(t("الصق لينك فيديو أو ملف فوق، والفار يجري يجيبه.", "Paste a video or file link above and the mouse runs off to fetch it."))
                    .font(.nz(14)).foregroundStyle(Color.nzMuted).multilineTextAlignment(.center)
            }
            .padding(.top, 20)
        } else if visibleJobs.isEmpty {
            Text(search.isEmpty ? t("مفيش حاجة هنا.", "Nothing here.") : t("مفيش نتايج للبحث ده.", "Nothing matches that search."))
                .font(.nz(14)).foregroundStyle(Color.nzMuted).padding(.top, 12)
        } else if filter != .active, search.isEmpty, manager.jobs.allSatisfy({ $0.status == .completed || $0.status == .failed }) {
            VStack(spacing: 4) {
                Image("MascotDive").resizable().scaledToFit().frame(width: 120)
                Text(t("كله خلص.", "All caught up.")).font(.nz(14)).foregroundStyle(Color.nzMuted)
            }
            .padding(.top, 8)
        }
    }
}
