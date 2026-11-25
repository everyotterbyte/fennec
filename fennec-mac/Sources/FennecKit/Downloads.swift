import CArchive
import Darwin
import Foundation

public final class ModelDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var session: URLSession?
    private var continuation: CheckedContinuation<URL, Error>?
    private let destination: URL
    private let expectedBytes: Int64?
    private let progress: @Sendable (Double) -> Void
    public init(destination: URL, expectedBytes: Int64? = nil, progress: @escaping @Sendable (Double) -> Void) { self.destination = destination; self.expectedBytes = expectedBytes; self.progress = progress }
    public func start(_ url: URL) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock(); defer { lock.unlock() }
                self.continuation = continuation
                let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
                self.session = session
                let task = session.downloadTask(with: url); self.task = task
                if Task.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: { self.cancel() }
    }
    public func cancel() { lock.lock(); defer { lock.unlock() }; task?.cancel() }
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedBytes ?? 0
        if total > 0 { progress(min(1, Double(totalBytesWritten) / Double(total))) }
    }
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard let response = downloadTask.response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else { throw FennecError("The model download failed. Try again later.") }
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch { finish(.failure(error)) }
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }
    private func finish(_ result: Result<URL, Error>) {
        lock.lock(); let continuation = self.continuation; self.continuation = nil; let session = self.session; self.session = nil; task = nil; lock.unlock()
        continuation?.resume(with: result); session?.finishTasksAndInvalidate()
    }
}

public enum ModelInstaller {
    public static func install(_ model: Model, root: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let spec = model.download, let url = URL(string: spec.url), url.scheme == "https" else { throw FennecError("This model has no secure download URL.") }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let free = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
            ?? ((try? FileManager.default.attributesOfFileSystem(forPath: root.path)[.systemFreeSize]) as? NSNumber)?.int64Value
        if let free, let needed = model.installationBytes, needed > free {
            throw FennecError("Not enough disk space: about \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) needed; \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free.")
        }
        let stage = root.appendingPathComponent(".download-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: stage) }
        let payload = stage.appendingPathComponent("payload")
        let download = ModelDownload(destination: payload, expectedBytes: spec.bytes, progress: progress)
        _ = try await download.start(url)
        try Task.checkCancellation()
        let size = (try FileManager.default.attributesOfItem(atPath: payload.path)[.size] as? NSNumber)?.int64Value
        guard size == spec.bytes, try ModelFiles.digest(payload) == spec.sha256 else { throw FennecError("The download’s size or SHA256 did not match. It was not installed.") }
        let ready = stage.appendingPathComponent("ready")
        try FileManager.default.createDirectory(at: ready, withIntermediateDirectories: false)
        if model.engine == .whisper { try FileManager.default.moveItem(at: payload, to: ready.appendingPathComponent("ggml-model.bin")) }
        else if model.engine == .transcribe { try FileManager.default.moveItem(at: payload, to: ready.appendingPathComponent("model.gguf")) }
        else { try extract(payload, into: ready, limit: max(spec.bytes * 12, 1_000_000_000)) }
        try Task.checkCancellation()
        // A ready marker appears only after both verification and extraction.
        try Data(spec.sha256.utf8).write(to: ready.appendingPathComponent(".verified"), options: .atomic)
        let destination = root.appendingPathComponent(model.id.replacingOccurrences(of: ":", with: "-"))
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw FennecError("The model is already installed.") }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: ready, to: destination)
        return destination
    }
    public static func extract(_ file: URL, into destination: URL, limit: Int64) throws {
        guard let archive = archive_read_new() else { throw FennecError("Could not open the model archive.") }
        defer { archive_read_free(archive) }
        archive_read_support_filter_bzip2(archive); archive_read_support_format_tar(archive)
        guard archive_read_open_filename(archive, file.path, 1_048_576) == ARCHIVE_OK else { throw FennecError("Could not read the model archive.") }
        var entry: OpaquePointer?
        var total: Int64 = 0
        var names = Set<String>()
        while true {
            try Task.checkCancellation()
            let result = archive_read_next_header(archive, &entry)
            if result == ARCHIVE_EOF { break }
            guard result == ARCHIVE_OK, let entry, let path = archive_entry_pathname(entry), archive_entry_symlink(entry) == nil, archive_entry_hardlink(entry) == nil else { throw FennecError("The archive contains an unsafe entry.") }
            let name = String(cString: path)
            let target = try ModelFiles.child(name, in: destination)
            let type = archive_entry_filetype(entry)
            guard type == AE_IFREG || type == AE_IFDIR else { throw FennecError("The archive contains a non-file entry.") }
            if type == AE_IFDIR { try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true); continue }
            guard names.insert(target.path).inserted else { throw FennecError("The archive contains duplicate files.") }
            let size = archive_entry_size(entry)
            guard size >= 0, size <= limit - total else { throw FennecError("The model archive exceeds its unpacked size limit.") }
            total += size
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let descriptor = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else { throw FennecError("Could not exclusively create a model file. The archive may contain duplicate paths.") }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            do {
                var buffer = [UInt8](repeating: 0, count: 1_048_576), written: Int64 = 0
                while true {
                    let count = archive_read_data(archive, &buffer, buffer.count)
                    guard count >= 0 else { throw FennecError("The archive data is damaged.") }
                    if count == 0 { break }
                    written += Int64(count)
                    guard written <= size else { throw FennecError("The archive file size is invalid.") }
                    try handle.write(contentsOf: Data(buffer.prefix(count)))
                }
                guard written == size else { throw FennecError("The archive file is incomplete.") }
                try handle.synchronize(); try handle.close()
            } catch { try? handle.close(); throw error }
        }
    }
    public static func find(_ name: String, in root: URL) throws -> URL {
        let direct = try ModelFiles.child(name, in: root)
        if FileManager.default.fileExists(atPath: direct.path) { return direct }
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { throw FennecError("The model folder cannot be read.") }
        for case let url as URL in enumerator {
            if (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true { enumerator.skipDescendants(); continue }
            if url.lastPathComponent == name { return url }
        }
        throw FennecError("The model is missing \(name). Remove the download and try again.")
    }
}
