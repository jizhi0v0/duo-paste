import Foundation
import Testing
import DuoPasteCore
@testable import duo_pasted

@MainActor
@Test func disabledSnapshotSchedulerPreservesBackupsAndCanResume() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let paths = Paths(root: root)
    paths.ensureExists()
    var config = Config.default
    config.automaticSnapshots = false
    try Config.write(config, to: paths.configFile)
    let deps = try AppDependencies(paths: paths)
    let old = try Snapshot.takeSnapshot(database: deps.database, paths: paths,
                                        now: Date().addingTimeInterval(-7200))
    let scheduler = SnapshotScheduler(deps: deps)
    defer { scheduler.stop() }
    scheduler.start()
    let retained = try Snapshot.list(snapshotsDir: paths.snapshotsDir)
    #expect(retained.map(\.url.lastPathComponent) == [old.lastPathComponent])
    scheduler.stop()
    scheduler.automaticSnapshots = true
    scheduler.start()
    #expect(try Snapshot.list(snapshotsDir: paths.snapshotsDir).count == 2)
}
