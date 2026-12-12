import Foundation
import DuoPasteCore

/// 小时级触发的快照调度器。启动时若距上次快照已 > interval 则立即先跑一次。
@MainActor
final class SnapshotScheduler {
    private let deps: AppDependencies
    private let interval: TimeInterval
    private var timer: Timer?
    var automaticSnapshots: Bool

    init(deps: AppDependencies, interval: TimeInterval = 3600) {
        self.deps = deps
        self.automaticSnapshots = deps.config.automaticSnapshots
        self.interval = interval
    }

    func start() {
        guard timer == nil else { return }

        // 启动时若需要补一次（首次或上次距今太久）
        if shouldRunImmediately() {
            runOnce()
        }

        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.runOnce()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func shouldRunImmediately() -> Bool {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: deps.paths.snapshotsDir.path) else {
            return true
        }
        let latest = entries
            .compactMap { Snapshot.parseDate(from: $0) }
            .max()
        guard let latest else { return true }
        return Date().timeIntervalSince(latest) > interval
    }

    private func runOnce() {
        if automaticSnapshots {
            createSnapshot()
        }
        // 快照开关只影响数据库备份，附件回收仍按小时执行。
        runOrphanBlobDrain()
        runBlobWatermarkGC()
    }

    private func createSnapshot() {
        do {
            let url = try Snapshot.takeSnapshot(database: deps.database, paths: deps.paths)
            let deleted = try Snapshot.prune(snapshotsDir: deps.paths.snapshotsDir)
            fputs("snapshot ok: \(url.lastPathComponent), pruned \(deleted.count)\n", stderr)
        } catch {
            fputs("snapshot failed: \(error)\n", stderr)
        }
    }

    private func runOrphanBlobDrain() {
        do {
            let result = try deps.evictor.drainOrphans()
            if result.freed > 0 {
                let suffix = result.capHit ? " (cap hit，剩余孤儿留下个 tick)" : ""
                fputs("blob-orphan-drain: freed \(result.freed) blobs \(result.bytes) bytes\(suffix)\n", stderr)
            }
        } catch {
            fputs("blob-orphan-drain failed: \(error)\n", stderr)
        }
    }

    /// blob GC 阈值——可用空间低于 lowBytes 时驱逐 LRU 直到 highBytes。
    /// 双水位 hysteresis 避免阈值上下抖动反复触发
    private static let lowWatermarkBytes: Int64 = 5 * 1024 * 1024 * 1024   // 5 GB
    private static let highWatermarkBytes: Int64 = 10 * 1024 * 1024 * 1024 // 10 GB

    private func runBlobWatermarkGC() {
        do {
            let blobsDir = deps.paths.blobsDir
            let result = try deps.evictor.evictToWatermark(
                lowBytes: Self.lowWatermarkBytes,
                highBytes: Self.highWatermarkBytes,
                availableBytes: { Volume.availableBytes(at: blobsDir) }
            )
            if result.freed > 0 {
                fputs("blob-evict: freed \(result.freed) blobs capHit=\(result.capHit)\n", stderr)
            }
        } catch {
            fputs("blob-evict failed: \(error)\n", stderr)
        }
    }
}
