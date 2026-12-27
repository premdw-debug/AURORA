import Foundation
import Testing
@testable import FileAccessService

@Test func normalizesSlashesAndWhitespace() {
    #expect(FilePathNormalizer.normalizeRelativePath("/Photos/2026//Trip/") == "Photos/2026/Trip")
    #expect(FilePathNormalizer.normalizeRelativePath("///") == "")
    #expect(FilePathNormalizer.normalizeRelativePath("folder/file.jpg") == "folder/file.jpg")
}

@Test func normalizesDecomposedUnicodeToNFC() {
    let nfd = "Cafe\u{0301}/Photo.heic"
    let nfc = "Caf\u{00E9}/Photo.heic"
    #expect(FilePathNormalizer.normalizeRelativePath(nfd) == nfc)
}

@Test func computesRelativePathFromVolumeRoot() {
    let root = URL(fileURLWithPath: "/Volumes/Media")
    let target = URL(fileURLWithPath: "/Volumes/Media/Trips/2026/img.jpg")
    #expect(FilePathNormalizer.relativePath(of: target, volumeRoot: root) == "Trips/2026/img.jpg")
}

@Test func volumeRelativePathNormalizesAndConformsToSendable() async {
    let a = VolumeRelativePath(volumeUUID: "VOL-1", relativePath: "/Photos//Trip/")
    let b = VolumeRelativePath(volumeUUID: "VOL-1", relativePath: "Photos/Trip")

    #expect(a == b)
    let received = await Task.detached { a }.value
    #expect(received.volumeUUID == "VOL-1")
    #expect(received.relativePath == "Photos/Trip")
}

@Test func fileResourceIDCodecIsDeterministicAndEqual() throws {
    let tempDir = FileManager.default.temporaryDirectory
    let fileURL = tempDir.appendingPathComponent("aurora-test-\(UUID().uuidString).txt")
    try Data("aurora".utf8).write(to: fileURL)
    defer { try? FileManager.default.removeItem(at: fileURL) }

    let first = try #require(try FileResourceIDCodec.encode(for: fileURL))
    let second = try #require(try FileResourceIDCodec.encode(for: fileURL))

    #expect(first.blob == second.blob)
    #expect(first.sha256Hex == second.sha256Hex)
    #expect(first.sha256Hex.count == 64)
    #expect(FileResourceIDCodec.areEqual(lhsBlob: first.blob, rhsBlob: second.blob) == true)
}

@Test func securityScopeLeaseBalancesStartAndStopCounts() async {
    final class Counter: @unchecked Sendable {
        var starts = 0
        var stops = 0
    }
    let counter = Counter()
    let lease = SecurityScopeLease(
        starter: { _ in
            counter.starts += 1
            return true
        },
        stopper: { _ in
            counter.stops += 1
        }
    )

    let url = URL(fileURLWithPath: "/tmp/aurora-lease-test")
    #expect(await lease.acquire(url) == true)
    #expect(await lease.acquire(url) == true)
    #expect(await lease.activeCount(for: url) == 2)
    #expect(counter.starts == 1)
    #expect(counter.stops == 0)

    await lease.release(url)
    #expect(await lease.activeCount(for: url) == 1)
    #expect(counter.stops == 0)

    await lease.release(url)
    #expect(await lease.activeCount(for: url) == 0)
    #expect(counter.stops == 1)

    // Extra release must be a safe no-op
    await lease.release(url)
    #expect(counter.stops == 1)
}
