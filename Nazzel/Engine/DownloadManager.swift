import Foundation
import UIKit

/// The queue: what to download, how many at once, and keeping it all on disk.
@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var jobs: [Job] = []
    @Published var engineVersion: String?
    @Published var engineError: String?

    private var running: [String: Task<Void, Never>] = [:]
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private let store = AppPaths.shared.data.appendingPathComponent("jobs.json")

    var maxConcurrent: Int {
        let value = UserDefaults.standard.integer(forKey: "maxConcurrent")
        return value == 0 ? 2 : min(5, max(1, value))
    }

    var keepAwake: Bool {
        UserDefaults.standard.object(forKey: "keepAwake") as? Bool ?? true
    }

    private init() {
        load()
        // Anything that was mid-download when the app closed carries on.
        for index in jobs.indices where jobs[index].isRunning {
            jobs[index].status = .queued
        }
    }

    /// Starts Python in the background as soon as the app opens.
    func warmUp() {
        Task {
            let reply = await PythonEngine.shared.call("version")
            if reply.ok {
                engineVersion = reply.string("yt_dlp")
                engineError = nil
            } else {
                engineError = reply.string("error")
            }
            schedule()
        }
    }

    // MARK: adding

    /// A link already waiting or downloading with the same quality is not added twice.
    func isDuplicate(url: String, item: Int?, choice: String) -> Bool {
        jobs.contains { $0.url == url && $0.item == item && $0.choice == choice && $0.status != .completed && $0.status != .failed }
    }

    @discardableResult
    func add(url: String, item: Int? = nil, choice: String, title: String, host: String,
             thumbnail: String?, kind: String, label: String?) -> Bool {
        if isDuplicate(url: url, item: item, choice: choice) { return false }
        let job = Job(id: UUID().uuidString, url: url, item: item, choice: choice, title: title, host: host,
                      thumbnail: thumbnail, kind: kind, label: label, status: .queued, createdAt: Date())
        jobs.insert(job, at: 0)
        save()
        schedule()
        return true
    }

    // MARK: running

    func schedule() {
        let waiting = jobs.filter { $0.status == .queued && running[$0.id] == nil }.sorted { $0.createdAt < $1.createdAt }
        for job in waiting where running.count < maxConcurrent {
            start(job.id)
        }
        updateBackgroundState()
    }

    private func start(_ id: String) {
        update(id) {
            $0.status = .downloading
            $0.error = nil
            $0.errorCode = nil
        }
        save()
        running[id] = Task { [weak self] in
            await self?.run(id)
            self?.running[id] = nil
            self?.schedule()
        }
        updateBackgroundState()
    }

    private func run(_ id: String) async {
        guard let job = job(id) else { return }
        let partialDir = AppPaths.shared.partial.appendingPathComponent(id, isDirectory: true)

        let poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled { break }
                let progress = await PythonEngine.shared.call("progress", ["job_id": id])
                self?.apply(progress: progress, to: id)
            }
        }

        var arg: [String: Any] = ["job_id": id, "url": job.url, "choice": job.choice, "out_dir": partialDir.path]
        if let item = job.item { arg["item"] = item }
        let result = await PythonEngine.shared.call("download", arg)
        poll.cancel()
        _ = await PythonEngine.shared.call("forget", ["job_id": id])

        // Paused or removed while it ran: nothing more to do.
        guard let current = self.job(id), current.status == .downloading else { return }

        guard result.ok else {
            let code = result.string("code") ?? "other"
            if code == "canceled" { return }
            update(id) {
                $0.status = .failed
                $0.errorCode = code
                $0.error = result.string("error")
                $0.speed = nil
                $0.eta = nil
            }
            save()
            return
        }

        update(id) {
            $0.status = .processing
            $0.speed = nil
            $0.eta = nil
            if let title = result.string("title"), !title.isEmpty { $0.title = title }
            if let label = result.string("label") { $0.label = label }
            if $0.thumbnail == nil { $0.thumbnail = result.string("thumbnail") }
        }
        do {
            let name = try await Finisher.finish(result: result, job: current)
            let size = (try? FileManager.default.attributesOfItem(atPath: AppPaths.shared.documents.appendingPathComponent(name).path)[.size] as? NSNumber)?.int64Value
            update(id) {
                $0.status = .completed
                $0.fileName = name
                $0.finishedAt = Date()
                if let size {
                    $0.total = size
                    $0.downloaded = size
                }
            }
            try? FileManager.default.removeItem(at: partialDir)
        } catch {
            update(id) {
                $0.status = .failed
                $0.errorCode = "join"
                $0.error = error.localizedDescription
            }
        }
        save()
    }

    private func apply(progress: [String: Any], to id: String) {
        guard progress.ok, let job = job(id), job.status == .downloading else { return }
        update(id) {
            $0.downloaded = progress.int64("downloaded") ?? $0.downloaded
            $0.total = progress.int64("total") ?? $0.total
            $0.speed = progress.double("speed")
            $0.eta = progress.double("eta")
        }
    }

    // MARK: actions

    func pause(_ id: String) {
        guard let job = job(id), job.status == .downloading || job.status == .queued else { return }
        update(id) {
            $0.status = .paused
            $0.speed = nil
            $0.eta = nil
        }
        save()
        if running[id] != nil {
            Task { _ = await PythonEngine.shared.call("cancel", ["job_id": id]) }
        }
        updateBackgroundState()
    }

    func resume(_ id: String) {
        guard let job = job(id), job.status == .paused || job.status == .failed else { return }
        update(id) {
            $0.status = .queued
            $0.error = nil
            $0.errorCode = nil
        }
        save()
        schedule()
    }

    /// Stops the job and deletes what it stored; a finished file too.
    func remove(_ id: String, deleteFile: Bool = true) {
        guard let job = job(id) else { return }
        jobs.removeAll { $0.id == id }
        save()
        if deleteFile, let url = job.fileURL { try? FileManager.default.removeItem(at: url) }
        let partialDir = AppPaths.shared.partial.appendingPathComponent(id, isDirectory: true)
        let task = running[id]
        Task {
            if task != nil {
                _ = await PythonEngine.shared.call("cancel", ["job_id": id])
                await task?.value
            }
            try? FileManager.default.removeItem(at: partialDir)
        }
        updateBackgroundState()
    }

    func clearFinished() {
        for job in jobs where job.status == .completed { remove(job.id) }
    }

    /// Network failures get one more go when the app comes back to the front.
    func retryNetworkFailures() {
        for job in jobs where job.status == .failed && job.errorCode == "network" { resume(job.id) }
    }

    // MARK: background and screen

    func updateBackgroundState() {
        let busy = !running.isEmpty
        UIApplication.shared.isIdleTimerDisabled = busy && keepAwake
        if busy && backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "downloads") { [weak self] in
                Task { @MainActor in self?.endBackgroundTask() }
            }
        } else if !busy {
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    // MARK: storage

    func job(_ id: String) -> Job? { jobs.first { $0.id == id } }

    private func update(_ id: String, _ change: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }

    private func load() {
        guard let data = try? Data(contentsOf: store) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        jobs = (try? decoder.decode([Job].self, from: data)) ?? []
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let data = try? encoder.encode(jobs) {
            try? data.write(to: store, options: .atomic)
        }
    }

    // MARK: links handed to the app

    /// nazzel://add?url=... (from a Shortcut in the Share sheet) or a plain link.
    func link(from url: URL) -> String? {
        if url.scheme == "http" || url.scheme == "https" { return url.absoluteString }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.first { $0.name == "url" || $0.name == "text" }?.value
    }
}
