import SwiftUI
import WebKit

struct SettingsView: View {
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lang") private var lang = "ar"
    @AppStorage("theme") private var theme = "system"
    @AppStorage("maxConcurrent") private var maxConcurrent = 2
    @AppStorage("keepAwake") private var keepAwake = true
    @State private var signedIn: Set<String> = []
    @State private var loginSite: Site?
    @State private var used: Int64 = 0
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            Form {
                Section(t("الشكل", "Appearance")) {
                    Picker(t("اللغة", "Language"), selection: $lang) {
                        Text("العربية").tag("ar")
                        Text("English").tag("en")
                    }
                    Picker(t("المظهر", "Theme"), selection: $theme) {
                        Text(t("زي الجهاز", "System")).tag("system")
                        Text(t("فاتح", "Light")).tag("light")
                        Text(t("غامق", "Dark")).tag("dark")
                    }
                }

                Section {
                    Stepper(value: $maxConcurrent, in: 1...5) {
                        HStack {
                            Text(t("تحميلات في نفس الوقت", "Downloads at the same time"))
                            Spacer()
                            Text("\(maxConcurrent)").monospacedDigit().foregroundStyle(Color.nzMuted)
                        }
                    }
                    .onChange(of: maxConcurrent) { _ in manager.schedule() }
                    Toggle(t("خلّي الشاشة منوّرة وهو بيحمّل", "Keep the screen on while downloading"), isOn: $keepAwake)
                        .onChange(of: keepAwake) { _ in manager.updateBackgroundState() }
                } header: {
                    Text(t("التحميل", "Downloading"))
                } footer: {
                    Text(t("الآيفون بيوقّف التحميل بعد شوية لو قفلت التطبيق أو الشاشة طفت. لما تفتحه تاني بيكمّل من مكان ما وقف.",
                           "iPhone stops downloads soon after you leave the app or the screen locks. Open it again and they continue where they stopped."))
                }

                Section {
                    ForEach(Site.all) { site in
                        HStack {
                            Text(site.name)
                            Spacer()
                            if signedIn.contains(site.id) {
                                Text(t("داخل", "Signed in")).foregroundStyle(Color.nzGreen).font(.nz(13))
                                Button(t("اخرج", "Sign out"), role: .destructive) {
                                    Task {
                                        await CookieJar.signOut(site)
                                        await refreshAccounts()
                                    }
                                }
                                .buttonStyle(.borderless)
                            } else {
                                Button(t("ادخل", "Sign in")) { loginSite = site }.buttonStyle(.borderless)
                            }
                        }
                    }
                } header: {
                    Text(t("الحسابات", "Accounts"))
                } footer: {
                    Text(t("بعض الفيديوهات (خصوصًا إنستجرام وفيسبوك) مش بتظهر غير لو داخل على حسابك. الدخول بيحصل جوّه التطبيق والكوكيز بتفضل على الآيفون بس.",
                           "Some videos (Instagram and Facebook especially) only show when you are signed in. You sign in inside the app; the cookies stay on this iPhone."))
                }

                Section {
                    HStack {
                        Text(t("الملفات اللي خلصت", "Finished files"))
                        Spacer()
                        Text(Format.bytes(used)).foregroundStyle(Color.nzMuted)
                    }
                    Button(t("امسح كل اللي خلص", "Delete all finished downloads"), role: .destructive) { confirmClear = true }
                } header: {
                    Text(t("التخزين", "Storage"))
                } footer: {
                    Text(t("الملفات موجودة في تطبيق الملفات ← على الآيفون ← نزّل.", "Your files are in the Files app → On My iPhone → Nazzel."))
                }

                Section(t("عن التطبيق", "About")) {
                    LabeledContent("Nazzel", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    LabeledContent("yt-dlp", value: manager.engineVersion ?? t("بيشتغل…", "starting…"))
                    Link(t("نسخة الكمبيوتر", "Desktop version"), destination: URL(string: "https://github.com/ahmed-el5hatib/nazzel")!)
                }
            }
            .navigationTitle(t("الإعدادات", "Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(t("تم", "Done")) { dismiss() } }
            }
            .task {
                await refreshAccounts()
                used = usedBytes()
            }
            .sheet(item: $loginSite, onDismiss: {
                Task {
                    await CookieJar.export()
                    await refreshAccounts()
                }
            }) { site in
                LoginView(site: site)
            }
            .confirmationDialog(t("كل الملفات اللي خلصت هتتمسح من الآيفون.", "Every finished file will be deleted from this iPhone."),
                                isPresented: $confirmClear, titleVisibility: .visible) {
                Button(t("امسحهم", "Delete them"), role: .destructive) {
                    manager.clearFinished()
                    used = usedBytes()
                }
            }
        }
    }

    private func refreshAccounts() async {
        var result: Set<String> = []
        for site in Site.all {
            if await CookieJar.isSignedIn(site) { result.insert(site.id) }
        }
        signedIn = result
    }

    private func usedBytes() -> Int64 {
        let urls = (try? FileManager.default.contentsOfDirectory(at: AppPaths.shared.documents, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return urls.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}

/// The site's own sign-in page, inside the app.
struct LoginView: View {
    let site: Site
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            WebView(url: site.loginURL)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(site.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button(t("تم", "Done")) { dismiss() } }
                }
        }
    }
}

struct WebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.customUserAgent = CookieJar.safariUserAgent
        view.allowsBackForwardNavigationGestures = true
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
