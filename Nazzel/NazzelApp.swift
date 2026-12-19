import AVFoundation
import SwiftUI

@main
struct NazzelApp: App {
    @StateObject private var manager = DownloadManager.shared
    @AppStorage("lang") private var lang = "ar"
    @AppStorage("theme") private var theme = "system"
    @Environment(\.scenePhase) private var scenePhase
    @State private var incoming: String?

    init() {
        if CommandLine.arguments.contains("--selftest") {
            SelfTest.start()
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView(incoming: $incoming)
                .environmentObject(manager)
                .environment(\.layoutDirection, lang == "en" ? .leftToRight : .rightToLeft)
                .environment(\.locale, Locale(identifier: lang == "en" ? "en" : "ar"))
                .preferredColorScheme(theme == "dark" ? .dark : theme == "light" ? .light : nil)
                .tint(Color.nzAccent)
                .id(lang)
                .onOpenURL { url in incoming = manager.link(from: url) }
                .task {
                    manager.warmUp()
                    await CookieJar.export()
                }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                manager.retryNetworkFailures()
                manager.schedule()
            }
        }
    }
}

/// `--selftest`: run in the iPhone simulator by the cloud build to prove that
/// Python, yt-dlp, the JavaScript solver and the joining all work on iOS.
enum SelfTest {
    static func say(_ line: String) {
        print("NZTEST " + line)
        fflush(stdout)
    }

    static func start() {
        Task.detached {
            var failures = 0
            let started = Date()
            func elapsed() -> String { String(format: "%.1fs", Date().timeIntervalSince(started)) }

            let resources = Bundle.main.resourcePath ?? ""
            let fm = FileManager.default
            say("bundle: app/nazzel_engine.py=\(fm.fileExists(atPath: resources + "/app/nazzel_engine.py")) python/lib=\((try? fm.contentsOfDirectory(atPath: resources + "/python/lib")) ?? [])")
            let version = await PythonEngine.shared.call("version")
            say("python+yt-dlp: \(version.ok ? "OK " + (version.string("yt_dlp") ?? "") : "FAIL " + (version.string("error") ?? "")) [\(elapsed())]")
            if !version.ok { failures += 1 }

            let js = await PythonEngine.shared.call("selftest_js")
            say("javascriptcore: \(js.ok ? "OK " + (js.string("out") ?? "") : "FAIL " + (js.string("error") ?? ""))")
            if !js.ok { failures += 1 }

            let solver = await PythonEngine.shared.call("selftest_solver")
            say("youtube challenge solved in javascriptcore: \(solver.ok ? "OK" : "FAIL " + (solver.string("error") ?? "")) [\(solver.double("seconds") ?? 0)s]")
            if !solver.ok { failures += 1 }

            // Picture-only MP4 + sound-only M4A, made by the cloud build with ffmpeg.
            let docs = AppPaths.shared.documents
            let video = docs.appendingPathComponent("selftest-video.mp4")
            let audio = docs.appendingPathComponent("selftest-audio.m4a")
            if fm.fileExists(atPath: video.path), fm.fileExists(atPath: audio.path) {
                do {
                    let joined = docs.appendingPathComponent("selftest-joined.mp4")
                    try await MediaJoiner.merge(video: video, audio: audio, to: joined)
                    let asset = AVURLAsset(url: joined)
                    let pictures = try await asset.loadTracks(withMediaType: .video).count
                    let sounds = try await asset.loadTracks(withMediaType: .audio).count
                    let seconds = try await asset.load(.duration).seconds
                    say("join picture+sound: \(pictures == 1 && sounds == 1 ? "OK" : "FAIL") video=\(pictures) audio=\(sounds) \(String(format: "%.1f", seconds))s")
                    if pictures != 1 || sounds != 1 { failures += 1 }
                    let sound = docs.appendingPathComponent("selftest-sound.m4a")
                    try await MediaJoiner.extractAudio(from: joined, to: sound)
                    let soundTracks = try await AVURLAsset(url: sound).loadTracks(withMediaType: .audio).count
                    say("take sound out of video: \(soundTracks == 1 ? "OK" : "FAIL")")
                    if soundTracks != 1 { failures += 1 }
                } catch {
                    say("join picture+sound: FAIL \(error.localizedDescription)")
                    failures += 1
                }
            } else {
                say("join picture+sound: FAIL test media missing")
                failures += 1
            }

            let probe = await PythonEngine.shared.call("probe", ["url": "https://www.youtube.com/watch?v=jNQXAC9IVRw"])
            if probe.ok {
                let keys = ((probe["options"] as? [[String: Any]]) ?? []).compactMap { $0.string("key") }
                say("youtube probe: OK \(keys) [\(elapsed())]")
            } else {
                say("youtube probe: NOTE \(probe.string("code") ?? "") \(probe.string("error") ?? "")")
            }

            let out = AppPaths.shared.partial.appendingPathComponent("selftest", isDirectory: true)
            let pair = await PythonEngine.shared.call("download", ["job_id": "st1", "url": "https://www.youtube.com/watch?v=jNQXAC9IVRw",
                                                                   "choice": "h144", "out_dir": out.path])
            if pair.ok, pair.bool("merge") {
                do {
                    let name = try await Finisher.finish(result: pair, job: Job(id: "st1", url: "", choice: "h144", title: "selftest-join",
                                                                                 host: "", kind: "video", status: .processing, createdAt: Date()))
                    say("youtube download+join: OK \(name) [\(elapsed())]")
                } catch {
                    say("youtube download+join: FAIL join \(error.localizedDescription)")
                    failures += 1
                }
            } else {
                say("youtube download: NOTE \(pair.string("code") ?? "") \(pair.string("error") ?? "") \(pair.bool("merge"))")
            }

            let file = await PythonEngine.shared.call("download", ["job_id": "st2", "url": "https://proof.ovh.net/files/1Mb.dat",
                                                                   "choice": "file", "out_dir": out.path])
            say("direct file: \(file.ok ? "OK" : "FAIL " + (file.string("error") ?? "")) [\(elapsed())]")
            if !file.ok { failures += 1 }

            let tiktok = await PythonEngine.shared.call("probe", ["url": "https://www.tiktok.com/@pokemonlife22/video/7059698374567611694"])
            say("tiktok probe: \(tiktok.ok ? "OK" : "NOTE " + (tiktok.string("error") ?? ""))")

            say(failures == 0 ? "RESULT PASS" : "RESULT FAIL \(failures)")
            exit(failures == 0 ? 0 : 1)
        }
    }
}
