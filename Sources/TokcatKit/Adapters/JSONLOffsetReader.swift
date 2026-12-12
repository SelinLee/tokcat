import Darwin
import Foundation

/// Shared byte-offset JSONL tail reader used by multiple agent adapters.
public final class JSONLOffsetReader {
    public private(set) var readOffsets: [String: UInt64]
    private var dirtyOffsets: [String: UInt64] = [:]
    private let fileManager: FileManager
    /// When true, files never seen before jump to EOF so only newly appended
    /// lines are emitted (avoids one-shot import of huge historical logs).
    public var bootstrapUnknownFilesAtEnd: Bool

    public init(
        initialOffsets: [String: UInt64] = [:],
        fileManager: FileManager = .default,
        bootstrapUnknownFilesAtEnd: Bool = false
    ) {
        // Offsets persisted by the app are already canonical. Keep the shared
        // dictionary copy-on-write unless a caller supplied a noncanonical key.
        var normalized = initialOffsets
        for (path, offset) in initialOffsets {
            let key = Self.normalizePath(path)
            guard key != path else { continue }
            normalized.removeValue(forKey: path)
            normalized[key] = max(normalized[key] ?? 0, offset)
        }
        self.readOffsets = normalized
        self.fileManager = fileManager
        self.bootstrapUnknownFilesAtEnd = bootstrapUnknownFilesAtEnd
    }

    public var currentOffsets: [String: UInt64] { readOffsets }

    public func drainDirtyOffsets() -> [String: UInt64] {
        let pending = dirtyOffsets
        dirtyOffsets.removeAll(keepingCapacity: true)
        return pending
    }

    /// Call only after a complete scan, using a normalized path. A file
    /// truncated and rewritten at the same path may move the cursor backwards.
    func markOffset(_ key: String, _ value: UInt64) {
        guard readOffsets[key] != value else { return }
        readOffsets[key] = value
        dirtyOffsets[key] = value
    }

    public func mergeOffsets(_ offsets: [String: UInt64]) {
        for (path, offset) in offsets {
            let key = Self.normalizePath(path)
            let next = max(readOffsets[key] ?? 0, offset)
            markOffset(key, next)
        }
    }

    /// Probe the current size independently of cached URL resource values.
    /// Fetching full Foundation attributes for each tracked log dominates idle polls.
    public func fileSize(of fileURL: URL) -> UInt64? {
        fileSize(at: fileURL.path)
    }

    func fileSize(at path: String) -> UInt64? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_size >= 0 else { return nil }
        return UInt64(info.st_size)
    }

    /// Whether `fileURL` may contain unread complete lines.
    /// Bootstrap-at-end files that were never seen are checkpointed here without
    /// opening the body — critical when trees contain thousands of historical logs.
    public func needsRead(fileURL: URL, knownSize: UInt64? = nil) -> Bool {
        let path = Self.normalizePath(fileURL.path)
        return needsRead(path: path, size: knownSize ?? fileSize(at: path))
    }

    private func needsRead(path: String, size: UInt64?) -> Bool {
        guard let size else { return false }

        if readOffsets[path] == nil {
            if bootstrapUnknownFilesAtEnd {
                markOffset(path, size)
                return false
            }
            return size > 0
        }
        return size != readOffsets[path]
    }

    /// A writer can truncate and reuse an existing path. A saved cursor
    /// beyond EOF belongs to the old file and must not hide new records.
    @discardableResult
    public func resetIfTruncated(_ fileURL: URL) -> Bool {
        let path = Self.normalizePath(fileURL.path)
        guard let old = readOffsets[path], let size = fileSize(of: fileURL), size < old else { return false }
        markOffset(path, 0)
        return true
    }

    /// Filters a listing down to files that actually need I/O.
    /// Unknown (bootstrap) files use catalog size; tracked files re-stat so a
    /// mid-TTL append is still noticed.
    public func filesNeedingRead(from files: [CachedFileInfo]) -> [URL] {
        files.compactMap { info in
            let size = readOffsets[info.path] == nil && bootstrapUnknownFilesAtEnd
                ? info.size : fileSize(at: info.path)
            return needsRead(path: info.path, size: size) ? info.url : nil
        }
    }

    /// URL-only convenience (stats each path).
    public func filesNeedingRead(from files: [URL]) -> [URL] {
        files.filter { needsRead(fileURL: $0) }
    }

    /// Returns newly completed lines (without trailing newlines) for `fileURL`.
    public func readNewCompleteLines(from fileURL: URL) -> [String] {
        readNewCompleteRecords(from: fileURL, path: Self.normalizePath(fileURL.path)) {
            String(decoding: $0, as: UTF8.self)
        }
    }

    /// Decode one line at a time. Keep decoded values private until the entire
    /// read succeeds, so a concurrent truncate cannot partially publish a batch.
    func readNewCompleteRecords<T>(from fileURL: URL, path: String, decode: (Data) -> T?) -> [T] {
        guard let size = fileSize(at: path) else { return [] }
        if size == 0 || (readOffsets[path] == nil && bootstrapUnknownFilesAtEnd) {
            markOffset(path, size)
            return []
        }
        let offset = readOffsets[path] ?? 0
        let start = offset > size ? 0 : offset
        guard size != offset else { return [] }
        var records: [T] = []
        do {
            // Some agents include usage in large content records. Keep the
            // complete line, even if it exceeds the Codex tool-output limit.
            let cursor = try JSONLStream.scan(fileURL, from: start, to: size, maxLineBytes: .max) { data, _ in
                if let record = decode(data) { records.append(record) }
            }
            markOffset(path, cursor)
            return records
        } catch {
            return []
        }
    }

    /// One row from a (possibly cached) directory walk.
    public struct CachedFileInfo: Sendable {
        public let url: URL
        let path: String
        public let size: UInt64
        public let modifiedAt: Date

        public init(url: URL, size: UInt64, modifiedAt: Date) {
            self.url = url
            self.path = JSONLOffsetReader.normalizePath(url.path)
            self.size = size
            self.modifiedAt = modifiedAt
        }
    }

    /// Cached recursive directory listings. Live polls often re-walk the same
    /// huge trees (OpenClaw / Claude / Codex); short TTL + root mtime keep this
    /// cheap without missing brand-new session files for long.
    private struct FileListCacheEntry {
        var files: [CachedFileInfo]
        var rootModifiedAt: Date?
        var cachedAt: Date
    }

    private var fileListCache: [String: FileListCacheEntry] = [:]
    /// Default reuse window for recursive enumerations.
    public var fileListCacheTTL: TimeInterval = 12

    /// Returns JSONL (or other) files under `root` (URLs only).
    public func enumerateJSONLFiles(
        under root: URL,
        matching pathExtension: String = "jsonl",
        recursive: Bool = true
    ) -> [URL] {
        enumerateJSONLFileInfos(under: root, matching: pathExtension, recursive: recursive).map(\.url)
    }

    /// Cache directory walks briefly. Live polls still check the size of
    /// already tracked files so an append is visible before the next walk.
    public func enumerateJSONLFileInfos(
        under root: URL,
        matching pathExtension: String = "jsonl",
        recursive: Bool = true
    ) -> [CachedFileInfo] {
        guard fileManager.fileExists(atPath: root.path) else {
            fileListCache.removeValue(forKey: cacheKey(root: root, pathExtension: pathExtension, recursive: recursive))
            return []
        }

        if !recursive {
            return listDirectoryFileInfos(at: root, matching: pathExtension)
        }

        let key = cacheKey(root: root, pathExtension: pathExtension, recursive: true)
        let rootModified = contentModificationDate(of: root)
        let now = Date()
        if let cached = fileListCache[key], cached.rootModifiedAt == rootModified,
           now.timeIntervalSince(cached.cachedAt) < fileListCacheTTL {
            // Deep changes may not touch the root. Keep the TTL as a fallback.
            return cached.files
        }

        var files: [CachedFileInfo] = []
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [
                .isRegularFileKey,
                .fileSizeKey,
                .contentModificationDateKey
            ],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == pathExtension else { continue }
            let values = try? fileURL.resourceValues(forKeys: [
                .isRegularFileKey,
                .fileSizeKey,
                .contentModificationDateKey
            ])
            if let isFile = values?.isRegularFile, !isFile { continue }
            let size = UInt64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate ?? .distantPast
            files.append(CachedFileInfo(url: fileURL, size: size, modifiedAt: modified))
        }

        fileListCache[key] = FileListCacheEntry(
            files: files,
            rootModifiedAt: rootModified,
            cachedAt: now
        )
        return files
    }

    /// Live poll candidates:
    /// - bootstrap-at-end readers: recent + already-tracked files (cheap on huge trees)
    /// - full-import readers: entire cached catalog (still skip open via size checks)
    public func candidateFileInfos(
        under root: URL,
        matching pathExtension: String = "jsonl",
        recursive: Bool = true,
        recentWithin: TimeInterval = 48 * 60 * 60,
        now: Date = Date()
    ) -> [CachedFileInfo] {
        if bootstrapUnknownFilesAtEnd {
            return liveFileInfos(
                under: root,
                matching: pathExtension,
                recursive: recursive,
                recentWithin: recentWithin,
                now: now
            )
        }
        return enumerateJSONLFileInfos(under: root, matching: pathExtension, recursive: recursive)
    }

    /// Live-path candidates only:
    /// - recently modified files (discover + bootstrap-at-end for brand new sessions)
    /// - already-tracked files whose catalog size advanced past the stored offset
    ///
    /// Deliberately does **not** pull the entire historical tree on first launch;
    /// cold files stay unknown until they receive a fresh mtime.
    public func liveFileInfos(
        under root: URL,
        matching pathExtension: String = "jsonl",
        recursive: Bool = true,
        recentWithin: TimeInterval = 48 * 60 * 60,
        now: Date = Date()
    ) -> [CachedFileInfo] {
        let all = enumerateJSONLFileInfos(under: root, matching: pathExtension, recursive: recursive)
        guard recentWithin > 0 else { return all }
        let cutoff = now.addingTimeInterval(-recentWithin)
        return all.filter { info in
            // Always re-check files we already tail — catalog size/mtime may be stale
            // within the listing TTL while the file is still growing.
            if readOffsets[info.path] != nil { return true }
            return info.modifiedAt >= cutoff
        }
    }

    /// Drop cached listings (tests / forced refresh).
    public func invalidateFileListCache() {
        fileListCache.removeAll(keepingCapacity: true)
    }

    private func listDirectoryFileInfos(at root: URL, matching pathExtension: String) -> [CachedFileInfo] {
        let contents = (try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var files: [CachedFileInfo] = []
        for fileURL in contents where fileURL.pathExtension == pathExtension {
            let values = try? fileURL.resourceValues(forKeys: [
                .fileSizeKey, .contentModificationDateKey, .isRegularFileKey
            ])
            if let isFile = values?.isRegularFile, !isFile { continue }
            files.append(
                CachedFileInfo(
                    url: fileURL,
                    size: UInt64(values?.fileSize ?? 0),
                    modifiedAt: values?.contentModificationDate ?? .distantPast
                )
            )
        }
        return files
    }

    private func cacheKey(root: URL, pathExtension: String, recursive: Bool) -> String {
        "\(Self.normalizePath(root.path))|\(pathExtension)|\(recursive ? "r" : "f")"
    }

    private func contentModificationDate(of url: URL) -> Date? {
        try? fileManager.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    /// Canonicalize a filesystem path for offset-map keys.
    /// Prefer a cheap standardization pass; only resolve the final path component
    /// style via `standardizingPath` so bulk offset bootstrap stays O(n) and cheap.
    /// Symlink resolution is intentionally avoided here — it was dominating launch
    /// time when thousands of historical WorkBuddy span keys were reloaded.
    public static func normalizePath(_ path: String) -> String {
        if path.isEmpty { return path }
        // Most keys are absolute paths produced by a directory walk. Preserve
        // Foundation's handling of /private, tilde, repeated slashes and dot paths.
        if isCanonicalAbsolutePath(path) { return path }
        // Preserve synthetic composite keys used by WorkBuddy (`file#spanId`).
        if let hashIndex = path.firstIndex(of: "#") {
            let filePart = String(path[..<hashIndex])
            let marker = String(path[hashIndex...])
            return normalizePath(filePart) + marker
        }
        return (path as NSString).standardizingPath
    }

    /// A single byte scan is sufficient for ASCII path separators, including
    /// paths with non-ASCII filenames. Stop at a WorkBuddy span marker.
    private static func isCanonicalAbsolutePath(_ path: String) -> Bool {
        let bytes = path.utf8
        guard bytes.first == UInt8(ascii: "/"), !bytes.starts(with: "/private/".utf8) else { return false }
        // 0, 1 or 2 means the component is still empty, "." or "..".
        // Any other character (or a third dot) makes it an ordinary name.
        var dots: Int? = 0
        for byte in bytes.dropFirst() {
            switch byte {
            case UInt8(ascii: "#"): return dots == nil
            case UInt8(ascii: "/"):
                guard dots == nil else { return false }
                dots = 0
            case UInt8(ascii: "."):
                if let count = dots { dots = count < 2 ? count + 1 : nil }
            default:
                dots = nil
            }
        }
        return dots == nil
    }
}

public enum AgentDateParsing {
    public static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return isoFractional.date(from: raw) ?? isoBasic.date(from: raw)
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}
