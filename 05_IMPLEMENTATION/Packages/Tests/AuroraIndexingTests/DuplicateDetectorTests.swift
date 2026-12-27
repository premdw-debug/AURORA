import AuroraIndexing
import Foundation
import Testing

@Test("Phase 6: DuplicateDetector finds exact duplicates and rejects same-size non-matches")
func phase6DuplicateDetector() throws {
    let fm = FileManager.default
    let tempDir = fm.temporaryDirectory.appendingPathComponent("aurora-dupes-\(UUID().uuidString)")
    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempDir) }

    // Create two identical files with different names
    let payload = Data(repeating: 0x42, count: 2048)
    let dupe1 = tempDir.appendingPathComponent("original.bin")
    let dupe2 = tempDir.appendingPathComponent("copy.bin")
    try payload.write(to: dupe1)
    try payload.write(to: dupe2)

    // Same size, different content -> must NOT be reported as duplicate
    var different = payload
    different[1024] = 0x99
    let unique = tempDir.appendingPathComponent("unique.bin")
    try different.write(to: unique)

    // Empty files -> skipped
    let empty1 = tempDir.appendingPathComponent("empty1.bin")
    let empty2 = tempDir.appendingPathComponent("empty2.bin")
    try Data().write(to: empty1)
    try Data().write(to: empty2)

    let groups = DuplicateDetector.findDuplicates(in: [dupe1, dupe2, unique, empty1, empty2])
    #expect(groups.count == 1)
    #expect(groups[0].urls.count == 2)
    #expect(groups[0].fileSizeBytes == 2048)
    #expect(groups[0].reclaimableBytes == 2048)
}
