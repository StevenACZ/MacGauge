import AppKit
import Combine
import Foundation
import MacFanCore
import os

@MainActor
final class AppModel: ObservableObject {
    let settings: AppSettingsStore
    let monitor: FanMonitor
    let systemStats: SystemStatsMonitor
    let loginManager: LaunchAtLoginManager
    let helperService: HelperCommandService

    @Published var isWriting = false
    @Published var isApplyingFanTarget = false
    @Published var lastActionMessage = "status.ready".localized
    @Published var isManualControlActive = false
    @Published private(set) var controlContested = false
    @Published private(set) var curveSuspended = false

    var presentSettings: ((SettingsTab) -> Void)?
    var presentFanControlGuide: (() -> Void)?

    private var fanApplyInFlight = false
    private let debounceWindow = DebounceWindow(delay: 0.55)
    private let targetRules = FanTargetRules()
    private var cancellables = Set<AnyCancellable>()
    private var manualApplyTask: Task<Void, Never>?
    private var curveTask: Task<Void, Never>?
    private var curveRunID: UUID?
    private var pendingFanTargetApply = false
    private let now: () -> Date
    private var stopRenewalTask: Task<Void, Never>?
    private var scheduleTimer: AnyCancellable?
    private var activeScheduleMode: FanControlMode?
    private var lastStopRenewal: Date?
    private var quitting = false
    @Published private var stopGate = FanStopGate()
    @Published private(set) var stopDeclined = false
    private var lastAppliedCurvePercent: Double?
    private var didRunLiveControl = false
    private var suppressManualApply = false
    private var pendingModeActivationAfterHelperReady = false
    private let contestedStreakLimit = 2
    private var contestedStreak = 0
    private let log = Logger(subsystem: "com.stevenacz.MacFan", category: "app-model")

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.now = now
        settings = AppSettingsStore(defaults: defaults)
        monitor = FanMonitor()
        systemStats = SystemStatsMonitor()
        loginManager = LaunchAtLoginManager()
        helperService = HelperCommandService()
        bindManualSlider()
        bindControlMode()
        bindSchedule()
        bindDangerousRanges()
        bindHelperReadiness()
        bindControlTick()
        bindCurveSnapshot()
        bindContestedState()
        bindSystemModules()
    }

    var manualTargetRPM: Double? {
        targetRPM(percent: manualDisplayPercent)
    }

    var actualRPM: Double? {
        monitor.snapshot.fan?.currentRPM
    }

    var fans: [FanInfo] {
        monitor.snapshot.fans
    }

    var manualDisplayPercent: Double {
        safeTarget(settings.manualPercent, snapshot: monitor.snapshot) ?? boundedManualPercent(settings.manualPercent)
    }

    var minimumFanPercent: Double {
        manualPercentRange.lowerBound
    }

    var manualPercentRange: ClosedRange<Double> {
        let range = targetRules.manualPercentRange(
            fans: monitor.snapshot.fans,
            dangerousUnlocked: settings.dangerousRangesUnlocked
        )
        guard range.lowerBound == 0, !supportsStop else { return range }
        return 20...range.upperBound
    }

    var curveTargetPercent: Double? {
        curveTargetPercent(for: monitor.snapshot.temperatureCelsius)
    }

    var effectiveCurveTargetPercent: Double? {
        effectiveCurveTargetPercent(for: monitor.snapshot)
    }

    var curveTargetRPM: Double? {
        guard let percent = effectiveCurveTargetPercent else { return nil }
        return targetRPM(percent: percent)
    }

    var helperReady: Bool {
        helperService.isReady
    }

    var helperStatusSummary: String {
        helperService.statusSummary
    }

    func start() {
        monitor.start(refreshIntervalSeconds: settings.controlTickSeconds)
        configureSchedule()
        helperService.startMonitoring()
        log.info(
            "app started mode=\(self.settings.controlMode.rawValue, privacy: .public)"
        )
    }

    func selectMode(_ mode: FanControlMode) {
        if settings.fanSchedule.enabled { settings.fanSchedule.enabled = false }
        if settings.controlMode != mode { settings.controlMode = mode }
    }

    func checkSchedule(at date: Date, calendar: Calendar = .autoupdatingCurrent) {
        guard !isWriting, !quitting,
            let mode = settings.fanSchedule.mode(at: date, calendar: calendar),
            activeScheduleMode != mode || settings.controlMode != mode
        else { return }
        activeScheduleMode = mode
        if settings.controlMode != mode {
            settings.controlMode = mode
        } else {
            handleControlModeChange(mode)
        }
    }

    private func bindSchedule() {
        settings.$fanSchedule
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.configureSchedule() }
            .store(in: &cancellables)
    }

    private func configureSchedule() {
        scheduleTimer = nil
        activeScheduleMode = nil
        guard settings.fanSchedule.enabled, settings.fanSchedule.valid, !quitting else { return }
        checkSchedule(at: now())
        scheduleTimer = Timer.publish(every: 1, tolerance: 0.2, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self else { return }
                self.checkSchedule(at: self.now())
            }
    }

    func authorizeHelper() {
        guard !isWriting else { return }
        isWriting = true
        lastActionMessage = "status.checking_helper".localized
        Task {
            do {
                try await helperService.userRepair()
                let cleanupMessage = (try? await helperService.removeLegacyHelper()) ?? "No legacy helper found."
                lastActionMessage =
                    cleanupMessage == "No legacy helper found."
                    ? "status.helper_ready".localized
                    : "status.helper_ready_cleanup".localized(cleanupMessage)
                log.info("helper repaired cleanup=\(cleanupMessage, privacy: .public)")
                activateSelectedModeAfterHelperReady()
            } catch {
                lastActionMessage = error.localizedDescription
                log.error("helper repair failed: \(error.localizedDescription, privacy: .public)")
            }
            isWriting = false
        }
    }

    func refreshHelperState() {
        helperService.requestImmediateRefresh()
    }

    func showFanControlGuide() {
        presentFanControlGuide?()
    }

    func openLoginItemsSettings() {
        helperService.openLoginItemsSettings()
    }

    func applyManualPercentNow() {
        guard helperReady else {
            lastActionMessage = helperStatusSummary
            return
        }
        isManualControlActive = true
        applyManualPercent()
    }

    func restoreAutomatic() {
        settings.fanSchedule.enabled = false
        pendingModeActivationAfterHelperReady = false
        isManualControlActive = false
        guard helperReady else {
            lastActionMessage = helperStatusSummary
            return
        }
        manualApplyTask?.cancel()
        stopRenewalTask?.cancel()
        stopCurveRun()
        curveSuspended = true
        pendingFanTargetApply = false
        isWriting = true
        lastActionMessage = "status.restoring_automatic".localized
        Task {
            do {
                lastActionMessage = try await helperService.restoreAutomatic()
                didRunLiveControl = false
                lastStopRenewal = nil
                stopDeclined = false
                monitor.refresh()
                resetManualSliderToAutomatic()
            } catch {
                lastActionMessage = error.localizedDescription
            }
            isWriting = false
        }
    }

    func setDangerousRangesUnlocked(_ unlocked: Bool) {
        guard !isWriting else { return }
        settings.dangerousRangesUnlocked = unlocked
    }

    func startCurveRun() {
        guard helperReady else {
            lastActionMessage = helperStatusSummary
            return
        }

        curveSuspended = false
        if curveTask != nil {
            return
        }

        let runID = UUID()
        curveRunID = runID
        curveTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.applyCurveTargetIfNeeded()
                try? await Task.sleep(nanoseconds: self.controlTickNanoseconds)
            }
            await MainActor.run {
                guard self?.curveRunID == runID else { return }
                self?.curveTask = nil
                self?.curveRunID = nil
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try loginManager.setEnabled(enabled)
            lastActionMessage = enabled ? "status.login_enabled".localized : "status.login_disabled".localized
        } catch {
            loginManager.refresh()
            lastActionMessage = "status.login_failed".localized(error.localizedDescription)
        }
    }

    func openSettings(tab: SettingsTab = .general) {
        presentSettings?(tab)
    }

    func quit() {
        NSApp.terminate(nil)
    }

    var needsHelperCoordinationOnQuit: Bool {
        (didRunLiveControl || fanApplyInFlight) && helperReady
    }

    /// Runs the quit-time helper handshake — restore automatic, or only
    /// disarm the helper's dead-man watchdog when the user keeps manual
    /// control on quit. `timeoutSeconds` only bounds the wait for the first
    /// result: the task group still awaits the helper child, so a wedged XPC
    /// connection adds that command's own timeout on top.
    func coordinateHelperForQuit(timeoutSeconds: Double = 2) async {
        quitting = true
        stopRenewalTask?.cancel()
        scheduleTimer = nil
        stopCurveRun()
        manualApplyTask?.cancel()
        let service = helperService
        let restoresAutomatic = settings.restoreAutomaticOnQuit || lastStopRenewal != nil || fanApplyInFlight
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                if restoresAutomatic {
                    _ = try? await service.restoreAutomatic()
                } else {
                    await service.disarmWatchdog()
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
            }
            await group.next()
            group.cancelAll()
        }
    }

    func estimatedRPM(for percent: Double) -> Double? {
        targetRPM(percent: boundedManualPercent(percent))
    }

    /// Raw percent-to-RPM conversion for the curve editor (bubble, axis, and
    /// point editor); unlike `estimatedRPM(for:)` it does not clamp the percent
    /// to the manual range, so axis ticks map honestly.
    func rpmEquivalent(for percent: Double) -> Double? {
        targetRPM(percent: percent)
    }

    private func targetRPM(percent: Double) -> Double? {
        guard let fan = monitor.snapshot.fan else { return nil }
        return try? targetRules.targetRPM(forPercent: percent, fan: fan)
    }

    private func bindManualSlider() {
        settings.$manualPercent
            .dropFirst()
            .sink { [weak self] percent in
                guard let self else { return }
                if self.settings.controlMode == .manual { self.restartStopGate(manualPercent: percent) }
                self.scheduleManualApply()
            }
            .store(in: &cancellables)
    }

    private func bindControlMode() {
        settings.$controlMode
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] mode in
                self?.handleControlModeChange(mode)
            }
            .store(in: &cancellables)
    }

    private func bindDangerousRanges() {
        monitor.readsStopTemperature = settings.dangerousRangesUnlocked
        settings.$dangerousRangesUnlocked
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] unlocked in
                self?.monitor.readsStopTemperature = unlocked
                if let self { self.updateStopGate(for: self.monitor.snapshot, unlocked: unlocked) }
                self?.reclampManualTarget(dangerousUnlocked: unlocked)
                if !unlocked {
                    Task { [weak self] in await self?.applyCurveTargetIfNeeded() }
                }
            }
            .store(in: &cancellables)
    }

    /// `$dangerousRangesUnlocked` publishes on willSet: the range must come from
    /// the received value, never read back from the store.
    private func reclampManualTarget(dangerousUnlocked: Bool) {
        let range = targetRules.manualPercentRange(
            fans: monitor.snapshot.fans,
            dangerousUnlocked: dangerousUnlocked
        )
        let clamped = min(max(settings.manualPercent, range.lowerBound), range.upperBound)
        guard clamped != settings.manualPercent else { return }

        suppressManualApply = true
        settings.manualPercent = clamped
        suppressManualApply = false

        guard settings.controlMode == .manual, helperReady else { return }
        applyManualPercentNow()
    }

    private func bindHelperReadiness() {
        helperService.$state
            .removeDuplicates()
            .sink { [weak self] state in
                guard state == .ready else { return }
                // $state publishes on willSet, so helperReady still reads the
                // old value here; hop one runloop to act on the committed one.
                DispatchQueue.main.async {
                    self?.activateSelectedModeAfterHelperReady()
                }
            }
            .store(in: &cancellables)
    }

    private func bindCurveSnapshot() {
        monitor.$snapshot
            .dropFirst()
            .sink { [weak self] snapshot in
                self?.updateStopGate(for: snapshot)
            }
            .store(in: &cancellables)
        monitor.steadyPoll
            .sink { [weak self] in
                guard let self else { return }
                self.updateStopGate(for: self.monitor.snapshot)
                guard self.settings.controlMode == .manual, self.stopGate.answer == .stop, self.lastStopRenewal == nil,
                    !self.fanApplyInFlight
                else { return }
                self.applyManualPercent()
            }
            .store(in: &cancellables)
        monitor.$snapshot
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, !self.fanApplyInFlight else { return }
                if self.settings.controlMode == .curve {
                    Task { await self.applyCurveTargetIfNeeded() }
                } else if self.isManualControlActive
                    && (self.settings.manualPercent == 0 || self.lastStopRenewal != nil
                        || !self.didRunLiveControl)
                {
                    self.applyManualPercent()
                }
            }
            .store(in: &cancellables)
    }

    private func bindControlTick() {
        settings.$controlTickSeconds
            .removeDuplicates()
            .sink { [weak self] seconds in
                self?.monitor.setRefreshInterval(seconds: seconds)
                self?.systemStats.setRefreshInterval(seconds: seconds)
            }
            .store(in: &cancellables)
    }

    /// The system stats monitor only runs while at least one menu bar module
    /// (CPU, RAM, network) is enabled; the Display previews run on simulated
    /// data instead.
    private func bindSystemModules() {
        Publishers.CombineLatest3(
            settings.$showsCPUModule,
            settings.$showsMemoryModule,
            settings.$showsNetworkModule
        )
        .map { $0 || $1 || $2 }
        .removeDuplicates()
        .sink { [weak self] anyModuleActive in
            guard let self else { return }
            if anyModuleActive {
                self.systemStats.start(refreshIntervalSeconds: self.settings.controlTickSeconds)
            } else {
                self.systemStats.stop()
            }
        }
        .store(in: &cancellables)
    }

    private func curveTargetPercent(for temperature: Double?) -> Double? {
        guard let temperature, temperature.isFinite,
            let curve = settings.curve
        else {
            return nil
        }
        return curve.percent(for: temperature)
    }

    var supportsStop: Bool { FanStopPolicy.supported(by: fans) }

    var stopProtected: Bool {
        let requested = settings.controlMode == .manual ? settings.manualPercent : curveTargetPercent
        return requested == 0 && supportsStop && settings.dangerousRangesUnlocked
            && safeTarget(0, snapshot: monitor.snapshot) == nil
    }

    private var stopWaiting: Bool {
        settings.controlMode == .curve && curveTargetPercent == 0 && supportsStop && settings.dangerousRangesUnlocked
            && stopGate.answer == .keepRunning
    }

    var stopNotice: String {
        if stopDeclined { return "curve.stop_declined".localized }
        if stopProtected { return "curve.stop_protected".localized }
        if stopWaiting { return "curve.stop_waiting".localized }
        if !supportsStop { return "curve.stop_unsupported".localized }
        if !settings.dangerousRangesUnlocked { return "curve.stop_locked".localized }
        return "curve.stop_hint".localized(Int(FanStopPolicy.temperatureLimit))
    }

    var curveTargetLabel: String {
        if stopDeclined { return "--" }
        if stopProtected { return "popover.auto".localized }
        guard let percent = effectiveCurveTargetPercent else { return "--" }
        return "\(AppFormatters.percent(percent))  \(AppFormatters.approximateRPM(curveTargetRPM))"
    }

    private func safeTarget(_ percent: Double, snapshot: FanSnapshot) -> Double? {
        FanStopPolicy.target(
            requested: percent, fans: snapshot.fans, unlocked: settings.dangerousRangesUnlocked,
            stop: stopGate.answer
        )
    }

    /// Settings and snapshots publish on willSet, so callers inside a sink pass
    /// the received value.
    private func updateStopGate(
        for snapshot: FanSnapshot, mode: FanControlMode? = nil, manualPercent: Double? = nil, unlocked: Bool? = nil
    ) {
        var gate = stopGate
        if unlocked ?? settings.dangerousRangesUnlocked {
            let manual = (mode ?? settings.controlMode) == .manual
            let request = { (margin: Double) -> Double? in
                guard FanStopPolicy.supported(by: snapshot.fans) else { return nil }
                if manual { return manualPercent ?? self.settings.manualPercent }
                return self.curveTargetPercent(for: snapshot.temperatureCelsius.map { $0 + margin })
            }
            gate.update(
                request: request(0), warmerRequest: request(FanStopPolicy.resumeMarginCelsius),
                temperature: snapshot.stopTemperatureCelsius, thermalState: snapshot.thermalState, now: now()
            )
        } else {
            gate = FanStopGate()
        }
        if gate != stopGate { stopGate = gate }
    }

    private func restartStopGate(mode: FanControlMode? = nil, manualPercent: Double? = nil) {
        stopGate = FanStopGate()
        updateStopGate(for: monitor.snapshot, mode: mode, manualPercent: manualPercent)
    }

    /// Only a firmware veto needs the user. Every other refusal retries once
    /// the gate allows it.
    func stopFailed(_ error: Error) {
        lastStopRenewal = nil
        lastAppliedCurvePercent = nil
        let refusal = (error as? HelperResponseError)?.stopRefusal ?? .interrupted
        if refusal == .firmware {
            stopDeclined = true
        } else {
            stopGate.stopEnded(refusal, now: now())
        }
    }

    private func effectiveCurveTargetPercent(for snapshot: FanSnapshot) -> Double? {
        guard let percent = curveTargetPercent(for: snapshot.temperatureCelsius) else { return nil }
        return safeTarget(percent, snapshot: snapshot)
    }

    private func handleControlModeChange(_ mode: FanControlMode) {
        pendingFanTargetApply = false
        stopDeclined = false
        restartStopGate(mode: mode)
        switch mode {
        case .manual:
            pendingModeActivationAfterHelperReady = !helperReady
            stopCurveRun()
            applyManualPercentNow()
        case .curve:
            pendingModeActivationAfterHelperReady = !helperReady
            lastAppliedCurvePercent = nil
            manualApplyTask?.cancel()
            isManualControlActive = false
            startCurveRun()
        }
    }

    private func activateSelectedModeIfNeeded() {
        guard helperReady else { return }

        switch settings.controlMode {
        case .manual:
            applyManualPercentNow()
        case .curve:
            startCurveRun()
        }
    }

    private func stopCurveRun() {
        guard curveTask != nil else { return }
        curveRunID = nil
        curveTask?.cancel()
        curveTask = nil
        lastAppliedCurvePercent = nil
    }

    private func scheduleManualApply() {
        guard !suppressManualApply else { return }
        guard settings.controlMode == .manual else { return }
        manualApplyTask?.cancel()
        guard helperReady else {
            isManualControlActive = false
            lastActionMessage = helperStatusSummary
            return
        }
        isManualControlActive = true
        let fireDate = debounceWindow.fireDate(after: Date())
        lastActionMessage = "status.applying_after_slider".localized
        manualApplyTask = Task { [weak self] in
            let delay = max(0, fireDate.timeIntervalSinceNow)
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.stopDeclined = false
                self?.applyManualPercent()
            }
        }
    }

    private func boundedManualPercent(_ percent: Double) -> Double {
        min(max(percent, manualPercentRange.lowerBound), manualPercentRange.upperBound)
    }

    private var controlTickNanoseconds: UInt64 {
        let seconds = min(
            max(settings.controlTickSeconds, AppSettingsStore.controlTickRange.lowerBound),
            AppSettingsStore.controlTickRange.upperBound
        )
        return UInt64(seconds * 1_000_000_000)
    }

    private func applyManualPercent() {
        Task { [weak self] in
            guard let self, self.settings.controlMode == .manual, self.isManualControlActive else { return }
            await self.applyCurrentTarget()
        }
    }

    private func applyCurveTargetIfNeeded() async {
        guard settings.controlMode == .curve, !curveSuspended, helperReady, !isWriting else { return }
        let percent = effectiveCurveTargetPercent
        if let percent, percent > 0, curvePercentChangeIsNegligible(lastAppliedCurvePercent, percent),
            !fanTargetOutOfSync, !fanApplyInFlight
        {
            return
        }
        await applyCurrentTarget()
    }

    private var fanTargetOutOfSync: Bool {
        guard didRunLiveControl, let percent = currentLivePercent else {
            return false
        }
        return anyFanContested(fans: monitor.snapshot.fans, percent: percent)
    }

    private func bindContestedState() {
        monitor.$snapshot
            .sink { [weak self] snapshot in
                self?.evaluateControlContested(for: snapshot)
            }
            .store(in: &cancellables)
    }

    private func evaluateControlContested(for snapshot: FanSnapshot) {
        // $snapshot publishes on willSet, so derive the live percent from the
        // received snapshot instead of re-reading the stale stored one.
        let livePercent: Double?
        switch settings.controlMode {
        case .manual:
            livePercent = manualDisplayPercent
        case .curve:
            livePercent = effectiveCurveTargetPercent(for: snapshot)
        }
        guard didRunLiveControl, !snapshot.fans.isEmpty, let percent = livePercent else {
            contestedStreak = 0
            controlContested = false
            return
        }
        let contested = anyFanContested(fans: snapshot.fans, percent: percent)
        if contested {
            contestedStreak += 1
        } else {
            contestedStreak = 0
        }
        controlContested = contestedStreak >= contestedStreakLimit
    }

    // Each fan has its own RPM limits, so the live percent must be converted
    // to a per-fan target before the contested comparison.
    private func anyFanContested(fans: [FanInfo], percent: Double) -> Bool {
        fans.contains { fan in
            FanContestedRules.isContested(
                mode: fan.mode,
                actualRPM: fan.currentRPM,
                targetRPM: try? targetRules.targetRPM(forPercent: percent, fan: fan)
            )
        }
    }

    private var currentLivePercent: Double? {
        switch settings.controlMode {
        case .manual:
            return manualDisplayPercent
        case .curve:
            return effectiveCurveTargetPercent
        }
    }

    private func renewGuardedStop() {
        stopRenewalTask?.cancel()
        stopRenewalTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(FanStopPolicy.renewalSeconds * 1_000_000_000))
            guard let self, !Task.isCancelled, self.lastStopRenewal != nil else { return }
            _ = await self.monitor.refreshNow()
            guard !Task.isCancelled, self.lastStopRenewal != nil else { return }
            await self.applyCurrentTarget()
        }
    }

    private func applyCurrentTarget() async {
        guard helperReady, !isWriting, !quitting else { return }
        let manual = settings.controlMode == .manual
        guard manual ? isManualControlActive : !curveSuspended else { return }
        if fanApplyInFlight {
            pendingFanTargetApply = true
            return
        }

        let percent = manual ? safeTarget(settings.manualPercent, snapshot: monitor.snapshot) : effectiveCurveTargetPercent
        if percent == 0 {
            guard !stopDeclined else { return }
            if let lastStopRenewal, (0..<FanStopPolicy.renewalSeconds).contains(Date().timeIntervalSince(lastStopRenewal)) {
                return
            }
        } else {
            if stopDeclined { stopDeclined = false }
        }
        guard percent != nil || didRunLiveControl else { return }
        fanApplyInFlight = true
        isApplyingFanTarget = manual
        do {
            if let percent {
                let result = try await helperService.setPercent(
                    percent, allowDangerous: settings.dangerousRangesUnlocked,
                    allowZero: percent == 0 && settings.dangerousRangesUnlocked, renewing: lastStopRenewal != nil
                )
                didRunLiveControl = true
                lastStopRenewal = percent == 0 ? Date() : nil
                if percent == 0, !quitting, !isWriting { renewGuardedStop() }
                lastAppliedCurvePercent = manual ? nil : percent
                if manual { lastActionMessage = result.message }
            } else {
                lastActionMessage = try await helperService.restoreAutomatic()
                didRunLiveControl = false
                lastAppliedCurvePercent = nil
                lastStopRenewal = nil
            }
            _ = await monitor.refreshNow()
        } catch {
            lastActionMessage = error.localizedDescription
            if percent == 0 {
                stopFailed(error)
                if (try? await helperService.restoreAutomatic()) != nil { didRunLiveControl = false }
            }
            log.error("fan target apply failed: \(error.localizedDescription, privacy: .public)")
        }
        fanApplyInFlight = false
        isApplyingFanTarget = false
        if pendingFanTargetApply {
            pendingFanTargetApply = false
            await applyCurrentTarget()
        }
    }

    private func curvePercentChangeIsNegligible(_ lhs: Double?, _ rhs: Double?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case (let lhs?, let rhs?):
            return abs(lhs - rhs) < 0.25
        default:
            return false
        }
    }

    private func resetManualSliderToAutomatic() {
        manualApplyTask?.cancel()
        suppressManualApply = true
        settings.manualPercent = minimumFanPercent
        suppressManualApply = false
        isManualControlActive = false
    }

    private func activateSelectedModeAfterHelperReady() {
        if let mode = settings.fanSchedule.mode(at: now()), mode != settings.controlMode {
            checkSchedule(at: now())
            return
        }
        if pendingModeActivationAfterHelperReady || settings.fanSchedule.enabled {
            pendingModeActivationAfterHelperReady = false
            activateSelectedModeIfNeeded()
            return
        }

        switch settings.controlMode {
        case .manual:
            guard didRunLiveControl else { return }
            log.info("re-applying manual target after helper became ready")
            applyManualPercentNow()
        case .curve:
            guard !curveSuspended else { return }
            log.info("starting persisted curve mode after helper became ready")
            startCurveRun()
        }
    }
}
