import Foundation

/// Where the app keeps things.
struct AppPaths {
    static let shared = AppPaths()

    /// Finished files. The Files app shows this folder as "On My iPhone › Nazzel".
    let documents: URL
    /// The queue, settings and sign-in cookies.
    let data: URL
    /// Half-finished downloads, one folder per job, so they can resume.
    let partial: URL
    /// yt-dlp's cache (YouTube's solved player code, mostly).
    let cache: URL

    private init() {
        let fm = FileManager.default
        documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        data = support.appendingPathComponent("Nazzel", isDirectory: true)
        partial = data.appendingPathComponent("partial", isDirectory: true)
        cache = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("yt-dlp", isDirectory: true)
        for dir in [documents, data, partial, cache] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

/// The embedded Python running yt-dlp.
///
/// Every call runs on a thread of its own with a large stack: Python needs more
/// than the 512 KB a secondary thread gets by default, and a download call
/// blocks for as long as the download takes.
final class PythonEngine {
    static let shared = PythonEngine()

    struct StartError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private let lock = NSLock()
    private var startTask: Task<Void, Error>?

    func start() async throws {
        lock.lock()
        if startTask == nil {
            startTask = Task.detached(priority: .userInitiated) { try await PythonEngine.runStart() }
        }
        let task = startTask!
        lock.unlock()
        try await task.value
    }

    private static func runStart() async throws {
        let resources = Bundle.main.resourcePath ?? ""
        let failure: String? = await onPythonThread {
            guard let pointer = nz_python_start(resources) else { return nil }
            defer { free(pointer) }
            return String(cString: pointer)
        }
        if let failure { throw StartError(message: failure) }
        let paths = AppPaths.shared
        _ = await rawCall("init", ["data_dir": paths.data.path, "cache_dir": paths.cache.path])
    }

    /// Calls a function of nazzel_engine.py with a JSON object; returns its JSON reply.
    func call(_ name: String, _ arg: [String: Any] = [:]) async -> [String: Any] {
        do {
            try await start()
        } catch {
            return ["ok": false, "code": "python", "error": error.localizedDescription]
        }
        return await PythonEngine.rawCall(name, arg)
    }

    private static func rawCall(_ name: String, _ arg: [String: Any]) async -> [String: Any] {
        let data = (try? JSONSerialization.data(withJSONObject: arg)) ?? Data("{}".utf8)
        let json = String(decoding: data, as: UTF8.self)
        let text: String = await onPythonThread {
            guard let pointer = nz_python_call(name, json) else { return "{}" }
            defer { free(pointer) }
            return String(cString: pointer)
        }
        let object = try? JSONSerialization.jsonObject(with: Data(text.utf8))
        return (object as? [String: Any]) ?? ["ok": false, "code": "python", "error": "The engine sent back something unreadable."]
    }

    static func onPythonThread<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let thread = Thread {
                continuation.resume(returning: work())
            }
            thread.stackSize = 16 << 20
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }
}

// MARK: - small JSON helpers

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? { self[key] as? String }
    func bool(_ key: String) -> Bool { (self[key] as? Bool) ?? false }
    func int64(_ key: String) -> Int64? {
        if let n = self[key] as? NSNumber { return n.int64Value }
        return nil
    }
    func double(_ key: String) -> Double? {
        if let n = self[key] as? NSNumber { return n.doubleValue }
        return nil
    }
    var ok: Bool { bool("ok") }
}
