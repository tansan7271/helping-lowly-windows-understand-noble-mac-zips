import Compression
import Foundation
import zlib

/// 윈도우에서도 그대로 풀리는 zip을 만든다 (Finder 우클릭 → "윈도우용으로 압축").
///
/// Finder의 "압축"이 만든 zip이 윈도우에서 깨지는 까닭 (과제를 제출하다 실제로 겪고 확인한 것):
///  - 파일 이름이 UTF-8이라는 표시(일반 목적 비트 11, 0x800)가 없다. 윈도우 기본 압축 풀기는 그러면 이름을
///    CP949로 읽다가 "압축(ZIP) 폴더가 올바르지 않습니다"로 아예 못 푼다.
///  - 한글 이름이 자모가 나뉜 형태(NFD)로 들어간다. 7-Zip으로 풀면 "ㄱㅏㄴㄷㅏ"처럼 쪼개져 나온다.
///  - `__MACOSX/._*`, `.DS_Store` 같은 맥 전용 파일이 섞인다.
/// 그래서 이름을 합친 형태(NFC)로 바꾸고, 영어·숫자가 아닌 이름에는 UTF-8 표시를 켜고, 맥 전용 파일을 뺀다.
/// 구조는 같은 문제를 Python zipfile로 풀어 윈도우 11 기본 압축 풀기에서 확인한 방식과 같게 맞췄다
/// (헤더 뒤에 크기를 따로 적는 "데이터 기술자" 없이, 폴더 항목도 따로 넣는다).
/// 맥에서 Finder로 풀면 이름이 다시 맥 방식(NFD)으로 바뀌어 나오는 것도 확인했다 (경로 안에서 형식이 섞이지 않는다).
///
/// 디스크와 메모리:
///  - 큰 파일도 1MB씩 읽고 쓴다. 조각마다 자동 해제 풀을 비워서 메모리가 쌓이지 않게 한다.
///  - zip은 임시 폴더에 먼저 만들고 다 된 뒤에 원래 자리로 옮긴다. 중간에 멈추거나 실패하면 지우고,
///    앱이 갑자기 꺼져 남은 것은 다음 실행 때 지운다 (`cleanUpLeftovers`).
///  - 검증용으로 임시 폴더에 한 번 더 푼다. 시작 전에 빈 공간이 넉넉한지 먼저 본다.
enum WindowsZip {
    struct Report {
        let zipURL: URL
        let files: Int
        let folders: Int
        let skippedMacFiles: Int
        let originalBytes: Int64
        let zipBytes: Int64
        /// 윈도우에서 문제가 될 수 있는 이름이나 건너뛴 항목.
        let warnings: [String]
        /// 따로 풀어 본 결과가 원본과 같은지. 같지 않으면 그 까닭.
        let verifyError: String?
        /// 원본 폴더의 한글 이름 중 맥 방식(NFD)과 윈도우 방식(NFC)이 섞여 있으면 각각의 수.
        /// zip 안에서는 전부 NFC로 맞추므로 zip에는 문제가 없지만, 원본 폴더를 맥 앱(Pure Data 등)에서 열 때
        /// 말썽의 후보였다 (확정된 원인은 아님).
        let mixedForms: (nfc: Int, nfd: Int)?
    }

    enum Phase { case compressing, verifying }

    /// 진행 상황: 단계, 지금까지 처리한 바이트, 전체 바이트, 지금 다루는 항목. 뒤 스레드에서 자주 불린다.
    typealias ProgressHandler = (Phase, Int64, Int64, String) -> Void

    /// 그만두라는 표시. 다른 스레드에서 읽고 쓴다.
    final class CancelToken: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
        func cancel() { lock.lock(); flag = true; lock.unlock() }
    }

    enum Failure: LocalizedError {
        case message(String)
        case cancelled
        var errorDescription: String? {
            switch self {
            case .message(let text): return text
            case .cancelled: return "취소했습니다."
            }
        }
    }

    private static let tempPrefix = "hlwunmz-zip-"

    /// 지난번에 앱이 갑자기 꺼져 임시 폴더에 남은 작업 파일을 지운다 (앱을 켤 때 부른다).
    static func cleanUpLeftovers() {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory
        for name in (try? fm.contentsOfDirectory(atPath: temp.path)) ?? [] where name.hasPrefix(tempPrefix) {
            try? fm.removeItem(at: temp.appendingPathComponent(name))
        }
    }

    /// 만들 zip의 자리. 폴더 하나만 골랐으면 "폴더 이름.zip", 여럿이면 "아카이브.zip".
    /// 같은 이름이 있으면 " 2", " 3"을 붙인다.
    static func destination(for urls: [URL]) -> URL? {
        guard let first = urls.first else { return nil }
        let folder = first.deletingLastPathComponent()
        let base = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "아카이브"
        var url = folder.appendingPathComponent(base + ".zip")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n).zip")
            n += 1
        }
        return url
    }

    /// 맥 전용이라 빼는 이름.
    private static func isMacJunk(_ name: String) -> Bool {
        name == ".DS_Store" || name.hasPrefix("._") || name == "__MACOSX" || name == ".localized"
            || name == "Icon\r"
    }

    /// 윈도우가 이름에 허락하지 않는 글자와 예약된 이름.
    private static let forbidden = CharacterSet(charactersIn: "<>:\"|?*\\")
    private static let reserved = Set(["CON", "PRN", "AUX", "NUL"] + (1...9).flatMap { ["COM\($0)", "LPT\($0)"] })

    private struct Item {
        let name: String     // zip 안 이름 (NFC, 폴더는 / 로 끝남)
        let source: URL?     // 폴더면 nil
        let size: Int64
        let mode: UInt16
        let modified: Date
    }

    /// 고른 파일·폴더들을 `destination`에 zip으로 묶는다. 오래 걸릴 수 있으니 메인 스레드가 아닌 곳에서 부른다.
    static func compress(_ urls: [URL], to destination: URL, cancel: CancelToken,
                         progress: ProgressHandler) throws -> Report {
        let fm = FileManager.default

        // 1) 담을 목록 만들기
        var items: [Item] = []
        var warnings: [String] = []
        var skipped = 0
        var nfcNames = 0, nfdNames = 0
        func add(_ url: URL, as path: String) throws {
            if cancel.isCancelled { throw Failure.cancelled }
            let name = url.lastPathComponent
            if isMacJunk(name) {
                skipped += 1
                return
            }
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey,
                                                         .contentModificationDateKey, .fileSizeKey])
            let attrs = try fm.attributesOfItem(atPath: url.path)
            let mode = UInt16(truncatingIfNeeded: (attrs[.posixPermissions] as? Int) ?? 0o644)
            let modified = values.contentModificationDate ?? Date()
            let nfc = path.precomposedStringWithCanonicalMapping
            checkName(nfc, into: &warnings)
            if !name.allSatisfy(\.isASCII) {
                if name == name.precomposedStringWithCanonicalMapping { nfcNames += 1 } else { nfdNames += 1 }
            }
            if values.isSymbolicLink == true {
                warnings.append("바로가기(심볼릭 링크)는 뺐습니다: \(nfc)")
                return
            }
            if values.isDirectory == true {
                items.append(Item(name: nfc + "/", source: nil, size: 0, mode: mode, modified: modified))
                let children = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                for child in children {
                    try add(child, as: path + "/" + child.lastPathComponent)
                }
            } else {
                items.append(Item(name: nfc, source: url, size: Int64(values.fileSize ?? 0),
                                  mode: mode, modified: modified))
            }
        }
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            try add(url, as: url.lastPathComponent)
        }
        let fileCount = items.filter { $0.source != nil }.count
        guard !items.isEmpty else { throw Failure.message("담을 파일이 없습니다.") }
        let originalBytes = items.reduce(Int64(0)) { $0 + $1.size }
        guard originalBytes < 0xFFFF_0000 else { throw Failure.message("4GB가 넘는 압축은 아직 만들 수 없습니다.") }

        // 빈 공간: zip(많아야 원본 크기)과 검증용으로 풀 자리(원본 크기)를 합친 만큼은 있어야 한다.
        let tempDir = fm.temporaryDirectory
        if let free = try? tempDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < originalBytes * 2 + 50_000_000 {
            let need = ByteCountFormatter.string(fromByteCount: originalBytes * 2, countStyle: .file)
            throw Failure.message("디스크 빈 공간이 모자랍니다. 압축과 검증에 \(need)쯤 필요합니다.")
        }

        // 2) 임시 폴더에 쓰기
        let work = tempDir.appendingPathComponent(tempPrefix + UUID().uuidString + ".zip")
        defer { try? fm.removeItem(at: work) } // 다 되면 옮기므로, 남아 있으면 실패나 취소다
        guard fm.createFile(atPath: work.path, contents: nil),
              let out = FileHandle(forWritingAtPath: work.path) else {
            throw Failure.message("임시 파일을 만들 수 없습니다.")
        }
        var done: Int64 = 0
        var central = Data()
        do {
            defer { try? out.close() }
            for item in items {
                if cancel.isCancelled { throw Failure.cancelled }
                let offset = try out.offset()
                let nameBytes = Data(item.name.utf8)
                let utf8Flag: UInt16 = item.name.allSatisfy(\.isASCII) ? 0 : 0x800
                let (dosTime, dosDate) = dosDateTime(item.modified)
                var crc: UInt32 = 0
                var compressed: UInt64 = 0
                var size: UInt64 = 0
                var method: UInt16 = 0

                if let source = item.source {
                    method = item.size == 0 ? 0 : 8
                    // 크기와 CRC는 다 쓴 뒤에 알 수 있어서 자리만 잡아 두고 나중에 채운다.
                    out.write(localHeader(name: nameBytes, flags: utf8Flag, method: method, time: dosTime, date: dosDate))
                    if method == 8 {
                        let before = done
                        (crc, compressed, size) = try deflate(source, into: out, cancel: cancel) { bytes in
                            progress(.compressing, before + bytes, originalBytes, item.name)
                        }
                    }
                    done += Int64(size)
                    let end = try out.offset()
                    try out.seek(toOffset: offset + 14)
                    var patch = Data()
                    patch.append(le32(crc)); patch.append(le32(UInt32(compressed))); patch.append(le32(UInt32(size)))
                    out.write(patch)
                    try out.seek(toOffset: end)
                } else {
                    out.write(localHeader(name: nameBytes, flags: utf8Flag, method: 0, time: dosTime, date: dosDate))
                }
                progress(.compressing, done, originalBytes, item.name)
                // 중앙 디렉터리 항목. 만든 곳은 Unix(3), 권한은 위쪽 16비트에, 폴더는 MS-DOS 폴더 표시(0x10)도.
                let external: UInt32 = item.source == nil
                    ? (UInt32(0o040755) << 16) | 0x10
                    : (UInt32(0o100000 | (item.mode & 0o777)) << 16)
                var c = Data()
                c.append(le32(0x0201_4b50)); c.append(le16(0x0314)); c.append(le16(20))
                c.append(le16(utf8Flag)); c.append(le16(method)); c.append(le16(dosTime)); c.append(le16(dosDate))
                c.append(le32(crc)); c.append(le32(UInt32(compressed))); c.append(le32(UInt32(size)))
                c.append(le16(UInt16(nameBytes.count))); c.append(le16(0)); c.append(le16(0))
                c.append(le16(0)); c.append(le16(0)); c.append(le32(external)); c.append(le32(UInt32(offset)))
                c.append(nameBytes)
                central.append(c)
            }
            let centralOffset = try out.offset()
            guard items.count < 0xFFFF, centralOffset < 0xFFFF_FFFF else {
                throw Failure.message("항목이 너무 많거나 너무 커서 아직 만들 수 없습니다.")
            }
            out.write(central)
            var end = Data()
            end.append(le32(0x0605_4b50)); end.append(le16(0)); end.append(le16(0))
            end.append(le16(UInt16(items.count))); end.append(le16(UInt16(items.count)))
            end.append(le32(UInt32(central.count))); end.append(le32(UInt32(centralOffset))); end.append(le16(0))
            out.write(end)
        }
        let zipBytes = ((try? fm.attributesOfItem(atPath: work.path)[.size]) as? NSNumber)?.int64Value ?? 0

        // 3) 따로 풀어서 맞춰 보기
        let verifyError = try verify(work, against: items, total: originalBytes, cancel: cancel, progress: progress)

        // 4) 원래 자리로 옮기기 (같은 디스크면 이름만 바뀐다)
        if cancel.isCancelled { throw Failure.cancelled }
        do {
            try fm.moveItem(at: work, to: destination)
        } catch {
            throw Failure.message("만든 zip을 옮기지 못했습니다: \(error.localizedDescription)")
        }
        return Report(zipURL: destination, files: fileCount, folders: items.count - fileCount, skippedMacFiles: skipped,
                      originalBytes: originalBytes, zipBytes: zipBytes, warnings: warnings, verifyError: verifyError,
                      mixedForms: nfcNames > 0 && nfdNames > 0 ? (nfcNames, nfdNames) : nil)
    }

    // MARK: 압축

    /// 파일 하나를 DEFLATE로 압축해 쓰면서 CRC를 잰다. 1MB씩 읽고, 조각마다 자동 해제 풀을 비운다
    /// (뒤 스레드에서는 풀이 작업이 끝날 때까지 안 비워져서, 그대로 두면 읽은 조각이 전부 메모리에 쌓인다).
    private static func deflate(_ url: URL, into out: FileHandle, cancel: CancelToken,
                                progress: (Int64) -> Void) throws -> (UInt32, UInt64, UInt64) {
        guard let input = FileHandle(forReadingAtPath: url.path) else {
            throw Failure.message("파일을 읽을 수 없습니다: \(url.lastPathComponent)")
        }
        defer { try? input.close() }
        let chunk = 1 << 20
        let outSize = 1 << 20
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: outSize)
        defer { destination.deallocate() }
        // Compression 프레임워크의 ZLIB은 머리말 없는 DEFLATE(RFC 1951)라 zip에 그대로 넣을 수 있다.
        var stream = compression_stream(dst_ptr: destination, dst_size: outSize,
                                        src_ptr: UnsafePointer(destination), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw Failure.message("압축을 시작할 수 없습니다.")
        }
        defer { compression_stream_destroy(&stream) }

        var crc: UInt = crc32(0, nil, 0)
        var compressed: UInt64 = 0
        var size: UInt64 = 0
        var last = false
        while !last {
            if cancel.isCancelled { throw Failure.cancelled }
            try autoreleasepool {
                let data = input.readData(ofLength: chunk)
                last = data.count < chunk // 마지막 조각 (빈 조각일 수도 있다)
                size += UInt64(data.count)
                try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    let bytes = raw.bindMemory(to: UInt8.self)
                    if let base = bytes.baseAddress, !data.isEmpty {
                        crc = zlib.crc32(crc, base, uInt(data.count))
                    }
                    stream.src_ptr = bytes.baseAddress ?? UnsafePointer(destination)
                    stream.src_size = data.count
                    let flags = last ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                    while true {
                        stream.dst_ptr = destination
                        stream.dst_size = outSize
                        let status = compression_stream_process(&stream, flags)
                        guard status != COMPRESSION_STATUS_ERROR else {
                            throw Failure.message("압축하다 문제가 생겼습니다: \(url.lastPathComponent)")
                        }
                        let produced = outSize - stream.dst_size
                        if produced > 0 {
                            out.write(Data(bytes: destination, count: produced))
                            compressed += UInt64(produced)
                        }
                        if status == COMPRESSION_STATUS_END { break }      // 마지막 조각까지 다 나왔다
                        if !last, stream.src_size == 0 { break }           // 이 조각은 다 넣었다: 다음 조각으로
                    }
                }
            }
            progress(Int64(size))
        }
        return (UInt32(truncatingIfNeeded: crc), compressed, size)
    }

    private static func localHeader(name: Data, flags: UInt16, method: UInt16, time: UInt16, date: UInt16) -> Data {
        var d = Data()
        d.append(le32(0x0403_4b50)); d.append(le16(20)); d.append(le16(flags)); d.append(le16(method))
        d.append(le16(time)); d.append(le16(date))
        d.append(le32(0)); d.append(le32(0)); d.append(le32(0)) // CRC, 압축 크기, 원래 크기: 나중에 채운다
        d.append(le16(UInt16(name.count))); d.append(le16(0))
        d.append(name)
        return d
    }

    private static func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private static func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }

    /// MS-DOS 날짜·시각 (zip이 쓰는 형식, 2초 단위, 이 맥의 현지 시각).
    private static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, c.year ?? 1980))
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        let day = UInt16((year - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, day)
    }

    // MARK: 이름 점검

    private static func checkName(_ path: String, into warnings: inout [String]) {
        for part in path.split(separator: "/").map(String.init) {
            if part.rangeOfCharacter(from: forbidden) != nil {
                warnings.append("윈도우에서 쓸 수 없는 글자(< > : \" | ? * \\)가 있습니다: \(path)")
            } else if part.hasSuffix(".") || part.hasSuffix(" ") {
                warnings.append("윈도우는 이름 끝의 점·공백을 지웁니다: \(path)")
            } else if reserved.contains(part.split(separator: ".").first.map { String($0).uppercased() } ?? "") {
                warnings.append("윈도우가 예약한 이름입니다: \(path)")
            } else {
                continue
            }
            return
        }
    }

    // MARK: 검증

    /// macOS 압축 풀기 도구(ditto)로 임시 폴더에 풀어, 이름(NFC로 비교)과 내용을 원본과 하나하나 맞춰 본다.
    /// 맞으면 nil, 아니면 까닭. 취소되면 던진다.
    private static func verify(_ zip: URL, against items: [Item], total: Int64, cancel: CancelToken,
                               progress: ProgressHandler) throws -> String? {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(tempPrefix + "check-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        progress(.verifying, 0, total, "")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zip.path, temp.path]
        do {
            try process.run()
        } catch {
            return "검증용으로 풀지 못했습니다: \(error.localizedDescription)"
        }
        while process.isRunning {
            if cancel.isCancelled {
                process.terminate()
                process.waitUntilExit()
                throw Failure.cancelled
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard process.terminationStatus == 0 else {
            return "검증용으로 풀지 못했습니다 (ditto 종료 코드 \(process.terminationStatus))."
        }

        // 풀린 것들의 이름 (NFC로 맞춰서). 임시 폴더 경로가 /var ↔ /private/var로 달리 보일 수 있어서,
        // 경로를 자르지 않고 상대 경로를 바로 받는다.
        var extracted: [String: URL] = [:]
        if let walker = fm.enumerator(atPath: temp.path) {
            for case let relative as String in walker {
                let url = temp.appendingPathComponent(relative)
                var isDir: ObjCBool = false
                fm.fileExists(atPath: url.path, isDirectory: &isDir)
                let name = relative.precomposedStringWithCanonicalMapping
                extracted[isDir.boolValue ? name + "/" : name] = url
            }
        }
        let expected = Set(items.map(\.name))
        if let missing = expected.subtracting(extracted.keys).sorted().first {
            return "풀어 보니 빠진 항목이 있습니다: \(missing)"
        }
        if let extra = Set(extracted.keys).subtracting(expected).sorted().first {
            return "풀어 보니 원본에 없는 항목이 있습니다: \(extra)"
        }
        var done: Int64 = 0
        for item in items {
            guard let source = item.source, let copy = extracted[item.name] else { continue }
            let before = done
            if try !sameContents(source, copy, cancel: cancel, progress: { bytes in
                progress(.verifying, before + bytes, total, item.name)
            }) {
                return "풀어 보니 내용이 다릅니다: \(item.name)"
            }
            done += item.size
            progress(.verifying, done, total, item.name)
        }
        return nil
    }

    /// 두 파일이 같은지 1MB씩 읽어 비교한다 (메모리에 한꺼번에 올리지 않는다).
    private static func sameContents(_ a: URL, _ b: URL, cancel: CancelToken,
                                     progress: (Int64) -> Void) throws -> Bool {
        guard let left = FileHandle(forReadingAtPath: a.path), let right = FileHandle(forReadingAtPath: b.path) else {
            return false
        }
        defer {
            try? left.close()
            try? right.close()
        }
        var compared: Int64 = 0
        while true {
            if cancel.isCancelled { throw Failure.cancelled }
            let (same, finished, count) = autoreleasepool { () -> (Bool, Bool, Int) in
                let x = left.readData(ofLength: 1 << 20)
                let y = right.readData(ofLength: 1 << 20)
                return (x == y, x.isEmpty, x.count)
            }
            if !same { return false }
            if finished { return true }
            compared += Int64(count)
            progress(compared)
        }
    }
}
