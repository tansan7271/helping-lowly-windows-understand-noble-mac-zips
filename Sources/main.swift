import AppKit
import SwiftUI

/// Finder 우클릭 메뉴에 "윈도우용으로 압축"을 더하는 앱.
///
/// 평소에는 떠 있지 않는다. Finder에서 그 메뉴를 고르면 macOS가 이 앱을 깨워 일을 맡기고,
/// 결과 창을 닫으면 앱도 끝난다. 앱을 직접 열면 쓰는 법을 알려 주는 창이 뜨고, 거기서 바로 파일을 고를 수도 있다.
/// Finder에서 파일을 이 앱 아이콘 위로 끌어다 놓아도 된다.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let jobs = ZipJobController()
    private var welcome: NSWindow?
    /// 실행되자마자 일이 들어왔는지 (그러면 안내 창을 띄우지 않는다).
    private var gotWork = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Finder 우클릭 메뉴 (Info.plist의 NSServices)
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        refreshServicesOnce()
        DispatchQueue.global(qos: .utility).async { WindowsZip.cleanUpLeftovers() }

        // Finder 메뉴로 깨어난 경우에는 곧바로 일이 들어온다. 잠깐 기다려도 없으면 직접 연 것이라 안내 창을 띄운다.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            MainActor.assumeIsolated {
                if !self.gotWork { self.showWelcome() }
            }
        }
    }

    /// 결과 창(과 안내 창)을 다 닫으면 끝낸다. 평소에 떠 있을 이유가 없다.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Finder에서 파일을 앱 아이콘 위로 끌어다 놓았을 때.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        gotWork = true
        welcome?.close()
        jobs.start(files)
    }

    /// Finder 우클릭 → "윈도우용으로 압축"
    @objc func compressForWindows(_ pasteboard: NSPasteboard, userData: String?,
                                  error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self],
                                           options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else {
            error.pointee = "고른 파일이 없습니다" as NSString
            return
        }
        gotWork = true
        welcome?.close()
        jobs.start(urls)
    }

    /// 새로 설치하거나 버전이 바뀌었을 때 한 번, 우클릭 메뉴 목록을 다시 읽게 한다
    /// (안 그러면 로그아웃했다 들어올 때까지 메뉴가 안 보일 수 있다).
    private func refreshServicesOnce() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let key = "servicesRefreshedFor"
        guard UserDefaults.standard.string(forKey: key) != version + Bundle.main.bundlePath else { return }
        UserDefaults.standard.set(version + Bundle.main.bundlePath, forKey: key)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/pbs")
        process.arguments = ["-update"]
        try? process.run()
    }

    private func showWelcome() {
        if welcome == nil {
            let view = WelcomeView(
                choose: { [weak self] in self?.chooseFiles() },
                close: { [weak self] in self?.welcome?.close() }
            )
            let host = NSHostingController(rootView: view)
            host.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: host)
            window.title = "윈도우용으로 압축"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            welcome = window
        }
        NSApp.activate(ignoringOtherApps: true)
        welcome?.makeKeyAndOrderFront(nil)
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "압축"
        panel.message = "윈도우용으로 압축할 파일이나 폴더를 고르세요."
        guard let window = welcome else { return }
        panel.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                guard response == .OK, !panel.urls.isEmpty else { return }
                self.gotWork = true
                self.jobs.start(panel.urls)
                self.welcome?.close()
            }
        }
    }
}

struct WelcomeView: View {
    let choose: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("맥에서 만든 zip을 윈도우에서도 깨끗하게").font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                Text("Finder에서 파일이나 폴더를 우클릭하고 **윈도우용으로 압축**을 고르세요.")
                Text("메뉴 맨 아래나 \"서비스\"(또는 \"빠른 동작\") 안에 있어요. 파일을 이 앱 아이콘 위로 끌어다 놓아도 됩니다.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3) {
                Text("• 한글 파일 이름이 윈도우에서 깨지거나 ㄱㅏㄴㄷㅏ처럼 쪼개지지 않게 맞춥니다.")
                Text("• 윈도우 기본 압축 풀기가 \"올바르지 않습니다\"라며 거부하지 않게 합니다.")
                Text("• .DS_Store 같은 맥 전용 파일은 뺍니다.")
                Text("• 다 만든 뒤 다시 풀어서 원본과 같은지 확인합니다.")
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("닫기") { close() }
                Button("파일·폴더 고르기…") { choose() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440, alignment: .leading)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
