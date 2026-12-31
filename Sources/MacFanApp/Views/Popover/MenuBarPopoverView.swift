import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var settings: AppSettingsStore
    @ObservedObject private var monitor: FanMonitor
    @ObservedObject private var helperService: HelperCommandService
    @ObservedObject private var localization = LocalizationManager.shared
    @ObservedObject private var updateManager = UpdateManager.shared

    init(model: AppModel) {
        self.model = model
        _settings = ObservedObject(initialValue: model.settings)
        _monitor = ObservedObject(initialValue: model.monitor)
        _helperService = ObservedObject(initialValue: model.helperService)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            identityHeader
            UpdateCard(manager: updateManager)
            metrics
            Divider()
            if monitor.snapshot.isFanless {
                fanlessNotice
            } else {
                controlBar
                if showsHelperBanner {
                    helperBanner
                        .transition(bannerTransition)
                }
                if model.controlContested {
                    StatusBanner(
                        severity: .warning,
                        icon: "exclamationmark.triangle.fill",
                        message: "banner.contested".localized
                    )
                    .transition(bannerTransition)
                }
                if model.stopDeclined || model.stopProtected {
                    StatusBanner(severity: .info, icon: "thermometer.medium", message: model.stopNotice)
                }
                modeContent
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            Divider()
            footer
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: Theme.Layout.panelWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(Theme.accent)
        .animation(Theme.Anim.mode, value: settings.controlMode)
        .animation(Theme.Anim.mode, value: model.controlContested)
        .animation(Theme.Anim.mode, value: model.curveSuspended)
        .animation(Theme.Anim.mode, value: helperService.state)
        .animation(Theme.Anim.mode, value: monitor.snapshot.isFanless)
        .id(localization.language)
    }

    private var bannerTransition: AnyTransition {
        .move(edge: .top).combined(with: .opacity)
    }

    private var identityHeader: some View {
        HStack(spacing: 10) {
            TintedIconCircle(icon: "fan.fill", tint: temperatureTint, size: 32, iconSize: 15)

            VStack(alignment: .leading, spacing: 1) {
                Text("MacGauge")
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
    }

    private var metrics: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(AppFormatters.temperaturePrecise(monitor.snapshot.temperatureCelsius, unit: settings.temperatureUnit))
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(Theme.Anim.value, value: monitor.snapshot.temperatureCelsius)
                    .frame(minWidth: 132, alignment: .leading)
                Spacer()
                if !monitor.snapshot.isFanless {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(headerRPMText)
                            .font(.system(.title3, design: .rounded, weight: .medium))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .animation(Theme.Anim.value, value: headerRPM)
                        Text(headerRPMLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if monitor.snapshot.fanCount > 1 {
                HStack(spacing: 6) {
                    ForEach(monitor.snapshot.fans, id: \.index) { fan in
                        FanRPMChip(fan: fan)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var fanlessNotice: some View {
        StatusBanner(
            severity: .info,
            icon: "leaf.fill",
            message: "banner.fanless".localized
        )
    }

    private var controlBar: some View {
        HStack(spacing: 12) {
            Picker("popover.mode".localized, selection: Binding(get: { settings.controlMode }, set: model.selectMode)) {
                ForEach(FanControlMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            .disabled(model.isWriting)

            Spacer(minLength: 0)

            if settings.fanSchedule.enabled {
                Image(systemName: "clock")
                    .help("schedule.hint".localized)
                    .accessibilityLabel("schedule.daily".localized)
            }
            if settings.controlMode == .manual {
                Button {
                    model.restoreAutomatic()
                } label: {
                    Label("popover.auto".localized, systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(!helperService.isReady || model.isWriting)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var modeContent: some View {
        switch settings.controlMode {
        case .manual:
            manualContent
                .transition(.opacity.combined(with: .move(edge: .top)))
        case .curve:
            curveContent
                .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    private var manualContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("popover.target".localized)
                Spacer()
                Text("\(AppFormatters.percent(model.manualDisplayPercent)) / \(AppFormatters.approximateRPM(model.manualTargetRPM))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(Theme.Anim.value, value: model.manualDisplayPercent)
            }

            ManualPercentSlider(
                value: $settings.manualPercent,
                range: model.manualPercentRange,
                step: 1,
                isDisabled: !helperService.isReady || model.isWriting
            )
            .opacity(model.isManualControlActive ? 1 : 0.58)
            .animation(Theme.Anim.easeOut, value: model.isManualControlActive)
        }
    }

    private var curveContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.curveSuspended {
                StatusBanner(
                    severity: .info,
                    icon: "pause.circle",
                    message: "banner.curve_suspended".localized,
                    actionTitle: "banner.action.resume_curve".localized,
                    actionDisabled: !helperService.isReady || model.isWriting,
                    action: { model.startCurveRun() }
                )
                .transition(bannerTransition)
            }

            HStack {
                Text("popover.curve_target".localized)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(model.curveTargetLabel)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(Theme.Anim.value, value: model.effectiveCurveTargetPercent)
            }
            .font(.callout)

            CurvePreview(
                points: settings.curvePoints,
                currentTemperature: monitor.snapshot.temperatureCelsius,
                targetPercent: model.effectiveCurveTargetPercent,
                percentRange: model.manualPercentRange,
                isEditingEnabled: false,
                animatesLiveMarker: true,
                estimatedRPM: { model.rpmEquivalent(for: $0) },
                currentRPM: monitor.snapshot.fan?.currentRPM,
                updatePoint: { _ in }
            )
            .frame(height: 168)
            .clipped()
        }
    }

    private var footer: some View {
        VStack(spacing: 2) {
            ActionRow(icon: "gearshape", title: "popover.settings".localized) {
                model.openSettings()
            }
            ActionRow(icon: "info.circle", title: "popover.about".localized) {
                AboutWindowController.shared.showAbout()
            }
            ActionRow(icon: "power", title: "popover.quit".localized, isDestructive: true) {
                model.quit()
            }
        }
    }

    private var subtitle: String {
        let chip = monitor.snapshot.chip
        if monitor.snapshot.isFanless {
            return chip
        }
        let count = monitor.snapshot.fanCount
        guard count > 0 else { return chip }
        return count == 1
            ? "popover.subtitle.one_fan".localized(chip)
            : "popover.subtitle.fans".localized(chip, count)
    }

    private var temperatureTint: Color {
        switch settings.visualRules.band(for: monitor.snapshot.temperatureCelsius) {
        case .normal:
            return Theme.accent
        case .medium:
            return .orange
        case .hot:
            return .red
        }
    }

    private var headerRPM: Double? {
        switch settings.controlMode {
        case .curve:
            return monitor.snapshot.fan?.currentRPM ?? monitor.snapshot.fan?.targetRPM ?? model.curveTargetRPM
        case .manual:
            return monitor.snapshot.fan?.currentRPM
        }
    }

    private var headerRPMText: String {
        let fan = monitor.snapshot.fan
        if settings.controlMode == .curve, fan?.currentRPM == nil, fan?.targetRPM == nil {
            return AppFormatters.approximateRPM(model.curveTargetRPM)
        }
        return AppFormatters.rpm(headerRPM)
    }

    private var headerRPMLabel: String {
        settings.controlMode == .curve ? "popover.rpm.actual".localized : "popover.rpm.current".localized
    }

    private var showsHelperBanner: Bool {
        HelperApprovalNotice.showsBanner(
            state: helperService.state,
            fanControlAvailable: !monitor.snapshot.isFanless
        )
    }

    private var helperBanner: some View {
        StatusBanner(
            severity: helperBannerSeverity,
            icon: helperBannerIcon,
            message: helperService.statusSummary,
            showsProgress: helperService.isRecovering || helperService.state == .unknown,
            actionTitle: helperBannerActionTitle,
            actionDisabled: model.isWriting,
            action: helperBannerAction
        )
    }

    private var helperBannerAction: (() -> Void)? {
        switch helperService.state {
        case .unknown, .ready, .reloading:
            return nil
        case .needsApproval, .needsAuthorization:
            return { model.showFanControlGuide() }
        case .stale, .unavailable, .failed:
            return { model.authorizeHelper() }
        }
    }

    private var helperBannerSeverity: StatusBanner.Severity {
        switch helperService.state {
        case .failed:
            return .error
        case .stale, .unavailable:
            return .warning
        case .unknown, .ready, .reloading, .needsApproval, .needsAuthorization:
            return .info
        }
    }

    private var helperBannerIcon: String {
        switch helperService.state {
        case .needsApproval:
            return "person.badge.shield.checkmark"
        case .failed:
            return "exclamationmark.octagon"
        default:
            return "lock.shield"
        }
    }

    private var helperBannerActionTitle: String? {
        switch helperService.state {
        case .unknown, .ready, .reloading:
            return nil
        case .needsApproval:
            return "banner.action.show_me_how".localized
        case .needsAuthorization:
            return "banner.action.set_up".localized
        case .stale, .unavailable, .failed:
            return "banner.action.fix".localized
        }
    }
}

struct StatusBanner: View {
    enum Severity {
        case info
        case warning
        case error

        var tint: Color {
            switch self {
            case .info: return .blue
            case .warning: return .orange
            case .error: return .red
            }
        }
    }

    let severity: Severity
    let icon: String
    let message: String
    var showsProgress = false
    var actionTitle: String?
    var actionDisabled = false
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            if showsProgress {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: icon)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(.borderless)
                        .font(.callout.weight(.semibold))
                        .disabled(actionDisabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .cardChrome(
            radius: Theme.Layout.rowRadius + 1,
            fill: severity.tint.opacity(0.12),
            stroke: severity.tint.opacity(0.18)
        )
        .foregroundStyle(severity.tint)
    }
}
