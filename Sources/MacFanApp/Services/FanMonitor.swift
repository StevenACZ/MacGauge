import Combine
import Foundation
import MacFanCore

struct FanSnapshot: Sendable {
    var model = SystemInfo.hardwareModel
    var chip = SystemInfo.chipName
    var thermalState = SystemInfo.thermalState
    var temperatureCelsius: Double?
    /// The unsmoothed reading that decides a fan stop, as judged by the helper.
    var stopTemperatureCelsius: Double?
    var fans: [FanInfo] = []
    var error: String?
    var updatedAt: Date?

    var fan: FanInfo? { fans.first }
    var fanCount: Int { fans.count }
    /// True once a successful read confirmed the machine has no fans (e.g. MacBook Air).
    var isFanless: Bool { error == nil && updatedAt != nil && fans.isEmpty }
}

@MainActor
final class FanMonitor: ObservableObject {
    @Published private(set) var snapshot = FanSnapshot()
    /// Fires for a poll that changed nothing, so time-based rules still advance.
    let steadyPoll = PassthroughSubject<Void, Never>()
    /// Reading every chip sensor is only worth it when a fan stop is possible.
    var readsStopTemperature = false

    private var refreshIntervalNanoseconds: UInt64 = FanMonitor.nanoseconds(forInterval: 1)
    private var pollTask: Task<Void, Never>?
    private var refreshTask: Task<FanSnapshot, Never>?
    private var refreshRunID: UUID?
    private var temperatureSmoother = TemperatureSmoother()
    private let pool = SMCPool()
    private let readQueue = DispatchQueue(label: "com.stevenacz.MacFan.fanmonitor.read", qos: .userInitiated)

    func start(refreshIntervalSeconds: Double = 1) {
        stop()
        temperatureSmoother.reset()
        refreshIntervalNanoseconds = Self.nanoseconds(forInterval: refreshIntervalSeconds)
        refresh()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let interval = self.refreshIntervalNanoseconds
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled else { return }
                self.refresh()
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        refreshTask?.cancel()
        pollTask = nil
        refreshTask = nil
        refreshRunID = nil
    }

    func setRefreshInterval(seconds: Double) {
        let interval = Self.nanoseconds(forInterval: seconds)
        guard interval != refreshIntervalNanoseconds else { return }
        refreshIntervalNanoseconds = interval
    }

    func refresh() {
        Task { [weak self] in
            _ = await self?.refreshNow()
        }
    }

    @discardableResult
    func refreshNow() async -> FanSnapshot {
        if let refreshTask {
            return await refreshTask.value
        }

        let runID = UUID()
        refreshRunID = runID

        let task = Task { [weak self, pool, readQueue, readsStopTemperature] in
            let rawSnapshot = await Self.readSnapshotAsync(
                pool: pool, queue: readQueue, readsStopTemperature: readsStopTemperature)
            guard let self else { return rawSnapshot }
            guard !Task.isCancelled, self.refreshRunID == runID else {
                return self.snapshot
            }

            var nextSnapshot = rawSnapshot
            nextSnapshot.temperatureCelsius = self.temperatureSmoother.update(with: nextSnapshot.temperatureCelsius)
            self.refreshTask = nil
            self.refreshRunID = nil
            self.publish(nextSnapshot)
            return nextSnapshot
        }
        refreshTask = task
        return await task.value
    }

    func publish(_ nextSnapshot: FanSnapshot) {
        guard snapshot.isMeaningfullyDifferent(from: nextSnapshot) else {
            steadyPoll.send()
            return
        }
        snapshot = nextSnapshot
    }

    nonisolated private static func readSnapshotAsync(
        pool: SMCPool, queue: DispatchQueue, readsStopTemperature: Bool
    ) async -> FanSnapshot {
        await withCheckedContinuation { (continuation: CheckedContinuation<FanSnapshot, Never>) in
            queue.async {
                continuation.resume(returning: Self.readSnapshot(using: pool, readsStopTemperature: readsStopTemperature))
            }
        }
    }

    nonisolated private static func readSnapshot(using pool: SMCPool, readsStopTemperature: Bool) -> FanSnapshot {
        do {
            return try pool.withClient { smc, temperatureReader in
                let fanController = FanController(smc: smc)
                let fans = try fanController.allFans()
                let stopTemperature =
                    readsStopTemperature && FanStopPolicy.supported(by: fans)
                    ? FanStopSensors.temperature(from: try temperatureReader.readings(includeAll: true)) : nil
                return FanSnapshot(
                    model: SystemInfo.hardwareModel,
                    chip: SystemInfo.chipName,
                    thermalState: SystemInfo.thermalState,
                    temperatureCelsius: try temperatureReader.representativeTemperature(),
                    stopTemperatureCelsius: stopTemperature,
                    fans: fans,
                    error: nil,
                    updatedAt: Date()
                )
            }
        } catch {
            return FanSnapshot(error: error.localizedDescription, updatedAt: Date())
        }
    }

    private static func nanoseconds(forInterval seconds: Double) -> UInt64 {
        let bounded = min(max(seconds, 0.5), 10)
        return UInt64(bounded * 1_000_000_000)
    }
}

extension FanSnapshot {
    fileprivate func isMeaningfullyDifferent(from other: FanSnapshot) -> Bool {
        model != other.model
            || chip != other.chip
            || thermalState != other.thermalState
            || fanCount != other.fanCount
            || error != other.error
            || FanStopPolicy.cool(temperature: stopTemperatureCelsius, thermalState: thermalState)
                != FanStopPolicy.cool(temperature: other.stopTemperatureCelsius, thermalState: other.thermalState)
            || FanStopPolicy.supported(by: fans) != FanStopPolicy.supported(by: other.fans)
            || valueChanged(temperatureCelsius, other.temperatureCelsius, tolerance: 0.2)
            || valueChanged(stopTemperatureCelsius, other.stopTemperatureCelsius, tolerance: 0.2)
            || zip(fans, other.fans).contains { fanChanged($0, $1) }
    }

    private func fanChanged(_ lhs: FanInfo?, _ rhs: FanInfo?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return false
        case (let lhs?, let rhs?):
            return lhs.index != rhs.index
                || lhs.name != rhs.name
                || lhs.mode != rhs.mode
                || lhs.modeKey != rhs.modeKey
                || valueChanged(lhs.currentRPM, rhs.currentRPM, tolerance: 20)
                || valueChanged(lhs.targetRPM, rhs.targetRPM, tolerance: 20)
                || valueChanged(lhs.minRPM, rhs.minRPM, tolerance: 1)
                || valueChanged(lhs.maxRPM, rhs.maxRPM, tolerance: 1)
        default:
            return true
        }
    }

    private func valueChanged(_ lhs: Double?, _ rhs: Double?, tolerance: Double) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return false
        case (let lhs?, let rhs?):
            return abs(lhs - rhs) >= tolerance
        default:
            return true
        }
    }
}

final class SMCPool: @unchecked Sendable {
    private var client: SMCClient?
    // Lives with the client so the temperature key discovery, thousands of
    // kernel calls on Macs without the preferred keys, runs once per client
    // instead of on every poll.
    private var temperatureReader: TemperatureReader?
    private let lock = NSLock()

    func withClient<T>(_ body: (SMCClient, TemperatureReader) throws -> T) throws -> T {
        let reused = try clientOrReuse()
        do {
            return try body(reused.client, reused.temperatureReader)
        } catch let error as SMCError {
            switch error {
            case .ioKit, .openFailed, .driverNotFound:
                invalidate()
                let fresh = try clientOrReuse()
                return try body(fresh.client, fresh.temperatureReader)
            default:
                throw error
            }
        }
    }

    func invalidate() {
        lock.lock()
        client = nil
        temperatureReader = nil
        lock.unlock()
    }

    private func clientOrReuse() throws -> (client: SMCClient, temperatureReader: TemperatureReader) {
        lock.lock()
        if let client, let temperatureReader {
            lock.unlock()
            return (client, temperatureReader)
        }
        lock.unlock()
        let new = try SMCClient()
        let reader = TemperatureReader(smc: new)
        lock.lock()
        client = new
        temperatureReader = reader
        lock.unlock()
        return (new, reader)
    }
}
