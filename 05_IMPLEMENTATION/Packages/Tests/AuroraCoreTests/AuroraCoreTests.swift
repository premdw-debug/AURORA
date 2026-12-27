import Foundation
import Testing
@testable import AuroraCore

@Test func auroraErrorDescriptionsAndEquatable() {
    let invalid = AuroraError.invalidInput(reason: "Path cannot be empty.")
    let unavailable = AuroraError.resourceUnavailable(description: "Volume is unmounted.")
    let failed = AuroraError.operationFailed(reason: "Write failed.")

    #expect(invalid.errorDescription == "Path cannot be empty.")
    #expect(unavailable.errorDescription == "Volume is unmounted.")
    #expect(failed.errorDescription == "Write failed.")
    #expect(invalid == .invalidInput(reason: "Path cannot be empty."))
    #expect(invalid != unavailable)
}

@Test func auroraErrorConformsToSendable() async {
    let error = AuroraError.operationFailed(reason: "Background failure.")
    let received = await Task.detached {
        error
    }.value

    #expect(received == error)
}

@Test func auroraLoggerCategoriesAreUniqueAndAccessible() {
    let rawValues = AuroraLogger.Category.allCases.map(\.rawValue)
    #expect(Set(rawValues).count == rawValues.count)
    #expect(AuroraLogger.subsystem == "local.aurora")

    _ = AuroraLogger.app
    _ = AuroraLogger.core
    _ = AuroraLogger.database
    _ = AuroraLogger.fileAccess
    _ = AuroraLogger.media
}
