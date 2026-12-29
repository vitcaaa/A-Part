import Foundation

final class UploadReceiver {
    private struct Upload { var final: URL, tmp: URL, handle: FileHandle, size: Int64, received: Int64 = 0 }

    var lang: Lang = .en
    private var uploads: [UInt32: Upload] = [:]
    private let result: (UInt32, Bool, String) -> Void
    private let saved: (String) -> Void

    init(result: @escaping (UInt32, Bool, String) -> Void, saved: @escaping (String) -> Void) {
        self.result = result
        self.saved = saved
    }

    private func sanitize(_ name: String) -> String {
        var s = String(String.UnicodeScalarView(name.unicodeScalars.map { $0.value < 32 || $0.value == 127 || "/\\:*?\"<>|".unicodeScalars.contains($0) ? "_" : $0 }))
        s = s.trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        if s.isEmpty { return T(lang, .upDefaultName) }
        while s.utf8.count > 200 { s.removeLast() }
        return s
    }

    private func unique(_ url: URL) -> URL {
        let fm = FileManager.default, ext = url.pathExtension, base = url.deletingPathExtension().lastPathComponent
        var u = url, n = 2
        while fm.fileExists(atPath: u.path) {
            u = url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        return u
    }

    func begin(_ id: UInt32, size: Int64, name: String) {
        let dir = Paths.uploads
        let free = (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        if size < 0 || (free.map { $0 > 0 && $0 - (64 << 20) < size } ?? false) { result(id, false, T(lang, .upNoSpace)); return }
        let final = unique(dir.appendingPathComponent(sanitize(name)))
        let tmp = unique(dir.appendingPathComponent("." + final.lastPathComponent + ".apart-part"))
        do {
            try Data().write(to: tmp, options: .withoutOverwriting)
            uploads[id] = Upload(final: final, tmp: tmp, handle: try FileHandle(forWritingTo: tmp), size: size)
            log("upload start: \(final.lastPathComponent) (\(size) bytes)")
        } catch {
            log("upload: \(error.localizedDescription)")
            result(id, false, T(lang, .upCantCreate, error.localizedDescription))
        }
    }

    func chunk(_ id: UInt32, _ data: Data) {
        guard var u = uploads[id] else { return }
        guard u.received + Int64(data.count) <= u.size else { abort(id, T(lang, .upWriteError, T(lang, .upTooMuch))); return }
        do { try u.handle.write(contentsOf: data) } catch { abort(id, T(lang, .upWriteError, error.localizedDescription)); return }
        u.received += Int64(data.count)
        uploads[id] = u
    }

    func end(_ id: UInt32, ok: Bool) {
        guard let u = uploads.removeValue(forKey: id) else { return }
        try? u.handle.close()
        let fm = FileManager.default
        guard ok else { try? fm.removeItem(at: u.tmp); log("upload cancelled by the phone"); return }
        guard u.received == u.size else { try? fm.removeItem(at: u.tmp); result(id, false, T(lang, .upIncomplete)); return }
        do {
            let final = unique(u.final)
            try fm.moveItem(at: u.tmp, to: final)
            log("upload saved: \(final.lastPathComponent)")
            result(id, true, final.lastPathComponent)
            saved(final.lastPathComponent)
        } catch {
            try? fm.removeItem(at: u.tmp)
            result(id, false, T(lang, .upCantSave, error.localizedDescription))
        }
    }

    private func abort(_ id: UInt32, _ text: String) {
        discard(id)
        result(id, false, text)
    }

    private func discard(_ id: UInt32) {
        guard let u = uploads.removeValue(forKey: id) else { return }
        try? u.handle.close()
        try? FileManager.default.removeItem(at: u.tmp)
    }

    func cleanUp() { for id in uploads.keys { discard(id) } }
}
