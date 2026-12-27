import AVFoundation
import Foundation

/// Where a recording stays until the teacher saves or discards it, so that a
/// cancelled dialog or a crash never loses a lesson.
struct RecordingVault: Sendable {
    let folder: URL

    init(folder: URL? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.folder = folder ?? base.appendingPathComponent("TeachLens", isDirectory: true)
            .appendingPathComponent("Recordings", isDirectory: true)
    }

    /// A free file name in the folder, which is created when needed.
    func newFile(named name: String, extension ext: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return Self.freeURL(in: folder, name: name, extension: ext)
    }

    /// `name.ext`, or `name 2.ext`, `name 3.ext`… when it is taken.
    static func freeURL(in folder: URL, name: String, extension ext: String) -> URL {
        var url = folder.appendingPathComponent("\(name).\(ext)")
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(number).\(ext)")
            number += 1
        }
        return url
    }

    /// Recordings never saved nor discarded, newest first. Files too small to
    /// hold a picture are skipped.
    func leftovers(minimumSize: Int = 50_000) -> [URL] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        return files
            .filter { ["mp4", "mov"].contains($0.pathExtension.lowercased()) }
            .compactMap { url -> (url: URL, date: Date)? in
                guard let values = try? url.resourceValues(forKeys: keys), (values.fileSize ?? 0) >= minimumSize else { return nil }
                return (url, values.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.date > $1.date }
            .map(\.url)
    }

    /// Whether a movie file, finished or not, has pictures to watch.
    static func isPlayable(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty,
              let duration = try? await asset.load(.duration) else { return false }
        return duration.isNumeric && duration.seconds > 0
    }

    /// Free space for new recordings, or nil when it can't be read.
    func freeBytes() -> Int64? {
        let values = try? folder.deletingLastPathComponent().deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init)
    }
}
