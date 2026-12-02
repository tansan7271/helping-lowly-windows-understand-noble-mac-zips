import AppKit
import SwiftUI

/// "윈도우용으로 압축" 작업 하나의 화면 상태. 진행 중에는 진행 막대, 끝나면 결과를 같은 창에 보여 준다.
/// (Command Line Tools에는 SwiftUI의 @State가 없어서 ObservableObject로 쓴다)
@MainActor
final class ZipJob: ObservableObject {
    enum State {
        case working
        case done(WindowsZip.Report)
        case failed(String)
    }

    @Published var state = State.working
    @Published var phase = WindowsZip.Phase.compressing
    @Published var fraction = 0.0
    @Published var item = ""
    let name: String
    let cancel = WindowsZip.CancelToken()

    init(name: String) {
        self.name = name
    }
}

/// 작업마다 창을 하나씩 띄우고, 압축은 뒤에서 한다. 창을 닫으면 작업도 그만둔다.
@MainActor
final class ZipJobController {
    private var windows: [ObjectIdentifier: NSWindow] = [:]
    private var closeObservers: [ObjectIdentifier: NSObjectProtocol] = [:]

    func start(_ urls: [URL]) {
        guard let destination = WindowsZip.destination(for: urls) else { return }
        let job = ZipJob(name: destination.lastPathComponent)
        var window: NSWindow?
        let view = ZipJobView(
            job: job,
            reveal: { url in NSWorkspace.shared.activateFileViewerSelecting([url]) },
            close: { window?.close() }
        )
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize] // 진행 화면 ↔ 결과 화면에 맞춰 창 크기가 바뀐다
        let created = NSWindow(contentViewController: host)
        created.title = "윈도우용으로 압축"
        created.styleMask = [.titled, .closable]
        created.isReleasedWhenClosed = false
        created.center()
        window = created
        let key = ObjectIdentifier(created)
        windows[key] = created
        closeObservers[key] = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: created, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                job.cancel.cancel() // 진행 중이었으면 그만둔다 (만들던 파일은 지운다)
                guard let self else { return }
                self.windows[key] = nil
                if let observer = self.closeObservers.removeValue(forKey: key) {
                    NotificationCenter.default.removeObserver(observer)
                }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        created.makeKeyAndOrderFront(nil)

        // 진행 상황은 뒤 스레드에서 1MB마다 오므로, 화면은 0.1초에 한 번만 고친다.
        let throttle = Throttle(interval: 0.1)
        let cancel = job.cancel
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try WindowsZip.compress(urls, to: destination, cancel: cancel) { phase, done, total, item in
                    guard throttle.ready() else { return }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            job.phase = phase
                            job.fraction = total > 0 ? Double(done) / Double(total) : 0
                            job.item = item
                        }
                    }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch result {
                    case .success(let report):
                        job.state = .done(report)
                    case .failure(WindowsZip.Failure.cancelled):
                        window?.close()
                    case .failure(let error):
                        job.state = .failed(error.localizedDescription)
                    }
                    if case .working = job.state { return }
                    // 결과는 앞으로 보여 주기만 하고 키보드 포커스는 가져오지 않는다. 기다리는 동안 다른 앱에서
                    // 치던 Enter가 그대로 "닫기"를 눌러 결과 창이 바로 닫혀 버렸다.
                    window?.orderFrontRegardless()
                }
            }
        }
    }
}

/// 여러 스레드에서 "지금 화면을 고쳐도 되나"를 묻는 간격 조절기.
private final class Throttle: @unchecked Sendable {
    private let lock = NSLock()
    private let interval: TimeInterval
    private var last: TimeInterval = 0

    init(interval: TimeInterval) {
        self.interval = interval
    }

    func ready() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - last >= interval else { return false }
        last = now
        return true
    }
}

struct ZipJobView: View {
    @ObservedObject var job: ZipJob
    let reveal: (URL) -> Void
    let close: () -> Void

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch job.state {
            case .working:
                Text("\(job.name) 압축하는 중…").font(.headline)
                ProgressView(value: job.fraction)
                Text(job.phase == .compressing ? "압축하는 중: \(job.item)" : "검증하는 중: \(job.item)")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                HStack {
                    Spacer()
                    Button("취소") { job.cancel.cancel() }
                        .keyboardShortcut(.cancelAction)
                }

            case .done(let report):
                Text("\(report.zipURL.lastPathComponent)을 압축했습니다").font(.headline)
                VStack(alignment: .leading, spacing: 4) {
                    Text("파일 \(report.files)개, 폴더 \(report.folders)개")
                    Text("원본 용량 \(size(report.originalBytes))")
                    Text("압축 후 용량 \(size(report.zipBytes))")
                }
                if let problem = report.verifyError {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("압축 후 검증에서 문제를 찾았습니다.")
                        Text(problem).foregroundStyle(.orange)
                    }
                } else {
                    Text("압축 후 검증을 완료했습니다.")
                }
                notes(report)
                HStack {
                    Spacer()
                    Button("Finder에서 보기") { reveal(report.zipURL) }
                    Button("닫기") { close() }
                        .keyboardShortcut(.defaultAction)
                }

            case .failed(let message):
                Text("\(job.name)을 압축하지 못했습니다").font(.headline)
                Text(message)
                HStack {
                    Spacer()
                    Button("닫기") { close() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .textSelection(.enabled)
        .padding(20)
        .frame(width: 440, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 알아 두면 좋은 것들 (작은 글씨).
    @ViewBuilder
    private func notes(_ report: WindowsZip.Report) -> some View {
        let lines: [String] = {
            var lines: [String] = []
            if report.skippedMacFiles > 0 {
                lines.append("맥 전용 파일 \(report.skippedMacFiles)개(.DS_Store 등)는 뺐습니다.")
            }
            if let mixed = report.mixedForms {
                lines.append("원본 폴더의 한글 이름이 두 가지 방식으로 섞여 있습니다 (윈도우식 \(mixed.nfc)개, 맥식 \(mixed.nfd)개). "
                    + "zip 안에서는 하나로 맞췄으니 압축에는 문제없습니다.")
            }
            lines += report.warnings.prefix(8)
            if report.warnings.count > 8 {
                lines.append("외 \(report.warnings.count - 8)개")
            }
            return lines
        }()
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(report.warnings.contains(line) ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
