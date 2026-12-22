import XCTest
@testable import GraftCore

final class SessionRegistryTests: XCTestCase {
    func testLiveMarkerSurvivesAge() throws {
        let file = try writeMarker(pid: getpid())
        defer { try? FileManager.default.removeItem(at: file) }

        let active = SessionRegistry.activeSessions()
        XCTAssertTrue(active.contains { $0.id == file.lastPathComponent })
    }

    func testMarkerCarriesRuntimeAndSessionDirectory() throws {
        let file = try writeMarker(
            pid: getpid(),
            runtime: "Sclereid",
            sessionDirectory: "/tmp/graft-session-test-123"
        )
        defer { try? FileManager.default.removeItem(at: file) }

        let session = SessionRegistry.activeSessions()
            .first { $0.id == file.lastPathComponent }
        XCTAssertEqual(session?.runtimeIdentifier, "Sclereid")
        XCTAssertEqual(session?.sessionDirectory, "/tmp/graft-session-test-123")
    }

    func testDeadMarkerIsReportedStaleAndRemoved() throws {
        let file = try writeMarker(
            pid: 999_999,
            runtime: "Sclereid",
            sessionDirectory: "/tmp/graft-session-dead"
        )

        XCTAssertFalse(
            SessionRegistry.activeSessions().contains { $0.id == file.lastPathComponent }
        )
        let stale = SessionRegistry.takeStaleSessions()
        XCTAssertTrue(stale.contains { $0.id == file.lastPathComponent })
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    private func writeMarker(
        pid: Int32,
        runtime: String = "Sclereid",
        sessionDirectory: String = "/tmp/graft-session"
    ) throws -> URL {
        SessionRegistry.prepare()
        let file = SessionRegistry.sessionsDirectory
            .appendingPathComponent("test-\(UUID().uuidString).session")
        let timestamp = Int(Date().timeIntervalSince1970) - 8 * 24 * 60 * 60
        let contents = "\(pid)\t\(timestamp)\tOld\t\(runtime)\t\(sessionDirectory)\n"
        try contents.write(to: file, atomically: true, encoding: .utf8)
        return file
    }
}
