import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as msicons;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/card_highlight.dart';
import '../../../extensions.dart';
import '../../../i18n/generated/strings.g.dart';
import '../../../utils_gui.dart';
import 'utilities_service.dart';

class const UtilitiesPage({super.key}) extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool hibernationStatus = ref.watch(hibernationStatusProvider);

    return ScaffoldPage.scrollable(
      padding: kScaffoldPagePadding,

      children: [
        const _HibernationCard(),
        if (hibernationStatus || kDebugMode) const _FastStartupCard(),
        const _ModernStandbyCard(),
        const _TMMonitoringCard(),
        // const _MPOCard(),
        const _UsageReportingCard(),
        const _WeeklyAppUpdatesCard(),
        const _WeeklySweepCard(kind: _SweepKind.teams),
        const _WeeklySweepCard(kind: _SweepKind.copilot),
        const _WeeklySweepCard(kind: _SweepKind.startExperiences),
        const _WeeklySweepCard(kind: _SweepKind.feedsPolicy),
        const _WeeklySweepCard(kind: _SweepKind.edgeUpdate),
        const _WeeklySweepCard(kind: _SweepKind.webView2),
      ].withSpacing(5),
    );
  }
}

class const _HibernationCard() extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool status = ref.watch(hibernationStatusProvider);

    return CardHighlight(
      icon: msicons.FluentIcons.sleep_20_regular,
      label: t.tweaksUtilitiesHibernate,
      description: t.tweaksUtilitiesHibernateDescription,
      action: CardToggleSwitch(
        value: status,
        onChanged: (value) async {
          value
              ? await ref.read(utilitiesServiceProvider).enableHibernation()
              : await ref.read(utilitiesServiceProvider).disableHibernation();
          ref.invalidate(hibernationStatusProvider);
        },
      ),
    );
  }
}

class const _FastStartupCard() extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool status = ref.watch(fastStartupStatusProvider);

    return CardHighlight(
      icon: msicons.FluentIcons.flash_20_regular,
      label: t.tweaksUtilitiesFastStartup,
      description: t.tweaksUtilitiesFastStartupDescription,
      action: CardToggleSwitch(
        value: status,
        requiresRestart: true,
        onChanged: (value) async {
          value
              ? ref.read(utilitiesServiceProvider).enableFastStartup()
              : await ref.read(utilitiesServiceProvider).disableFastStartup();
          ref.invalidate(fastStartupStatusProvider);
        },
      ),
    );
  }
}

class const _ModernStandbyCard() extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool status = ref.watch(statusModernStandbyStatusProvider);

    return CardHighlight(
      icon: msicons.FluentIcons.power_20_regular,
      label: t.tweaksUtilitiesModernStandby,
      description: t.tweaksUtilitiesModernStandbyDescription,
      action: CardToggleSwitch(
        value: status,
        onChanged: (value) async {
          value
              ? await ref.read(utilitiesServiceProvider).enableModernStandby()
              : await ref.read(utilitiesServiceProvider).disableModernStandby();
          ref.invalidate(statusModernStandbyStatusProvider);
        },
      ),
      children: [CardListTile(title: t.tweaksUtilitiesModernStandbyFullDescription)],
    );
  }
}

class const _TMMonitoringCard() extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool status = ref.watch(tmMonitoringStatusProvider);

    return CardHighlight(
      icon: FluentIcons.task_manager,
      label: t.tweaksUtilitiesTMMonitoring,
      description: t.tweaksUtilitiesTMMonitoringDescription,
      action: CardToggleSwitch(
        value: status,
        requiresRestart: true,
        onChanged: (value) async {
          value
              ? await ref.read(utilitiesServiceProvider).enableTMMonitoring()
              : await ref.read(utilitiesServiceProvider).disableTMMonitoring();
          ref.invalidate(tmMonitoringStatusProvider);
        },
      ),
    );
  }
}

class const _UsageReportingCard() extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool status = ref.watch(usageReportingStatusProvider);

    return CardHighlight(
      icon: msicons.FluentIcons.battery_checkmark_20_regular,
      label: t.tweaksUtilitiesUsageReporting,
      description: t.tweaksUtilitiesUsageReportingDescription,
      action: CardToggleSwitch(
        value: status,
        onChanged: (value) async {
          value
              ? await ref.read(utilitiesServiceProvider).enableUsageReporting()
              : await ref.read(utilitiesServiceProvider).disableUsageReporting();
          ref.invalidate(usageReportingStatusProvider);
        },
      ),
    );
  }
}

class const _WeeklyAppUpdatesCard() extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool status = ref.watch(weeklyAppUpdatesStatusProvider);

    return CardHighlight(
      icon: msicons.FluentIcons.arrow_sync_20_regular,
      label: t.tweaksUtilitiesWeeklyAppUpdates,
      description: t.tweaksUtilitiesWeeklyAppUpdatesDescription,
      action: CardToggleSwitch(
        value: status,
        onChanged: (value) async {
          value
              ? await ref.read(utilitiesServiceProvider).enableWeeklyAppUpdates()
              : await ref.read(utilitiesServiceProvider).disableWeeklyAppUpdates();
          ref.invalidate(weeklyAppUpdatesStatusProvider);
        },
      ),
    );
  }
}

enum _SweepKind { teams, copilot, startExperiences, feedsPolicy, edgeUpdate, webView2 }

/// One switch per sweep that the weekly task runs after the winget upgrade (see `WEEKLY-UPDATE.ps1`).
class const _WeeklySweepCard({super.key, required final _SweepKind kind}) extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final UtilitiesService service = ref.read(utilitiesServiceProvider);
    final bool status = switch (kind) {
      _SweepKind.teams => ref.watch(weeklySweepTeamsStatusProvider),
      _SweepKind.copilot => ref.watch(weeklySweepCopilotStatusProvider),
      _SweepKind.startExperiences => ref.watch(weeklySweepStartExperiencesStatusProvider),
      _SweepKind.feedsPolicy => ref.watch(weeklySweepFeedsPolicyStatusProvider),
      _SweepKind.edgeUpdate => ref.watch(weeklySweepEdgeUpdateStatusProvider),
      _SweepKind.webView2 => ref.watch(weeklySweepWebView2StatusProvider),
    };
    final String label = switch (kind) {
      _SweepKind.teams => t.tweaksUtilitiesWeeklySweepTeams,
      _SweepKind.copilot => t.tweaksUtilitiesWeeklySweepCopilot,
      _SweepKind.startExperiences => t.tweaksUtilitiesWeeklySweepStartExperiences,
      _SweepKind.feedsPolicy => t.tweaksUtilitiesWeeklySweepFeedsPolicy,
      _SweepKind.edgeUpdate => t.tweaksUtilitiesWeeklySweepEdgeUpdate,
      _SweepKind.webView2 => t.tweaksUtilitiesWeeklySweepWebView2,
    };
    final String description = switch (kind) {
      _SweepKind.teams => t.tweaksUtilitiesWeeklySweepTeamsDescription,
      _SweepKind.copilot => t.tweaksUtilitiesWeeklySweepCopilotDescription,
      _SweepKind.startExperiences => t.tweaksUtilitiesWeeklySweepStartExperiencesDescription,
      _SweepKind.feedsPolicy => t.tweaksUtilitiesWeeklySweepFeedsPolicyDescription,
      _SweepKind.edgeUpdate => t.tweaksUtilitiesWeeklySweepEdgeUpdateDescription,
      _SweepKind.webView2 => t.tweaksUtilitiesWeeklySweepWebView2Description,
    };

    return CardHighlight(
      icon: msicons.FluentIcons.arrow_sync_20_regular,
      label: label,
      description: description,
      action: CardToggleSwitch(
        value: status,
        onChanged: (value) async {
          switch (kind) {
            case _SweepKind.teams:
              value ? await service.enableWeeklySweepTeams() : await service.disableWeeklySweepTeams();
              ref.invalidate(weeklySweepTeamsStatusProvider);
            case _SweepKind.copilot:
              value ? await service.enableWeeklySweepCopilot() : await service.disableWeeklySweepCopilot();
              ref.invalidate(weeklySweepCopilotStatusProvider);
            case _SweepKind.startExperiences:
              value
                  ? await service.enableWeeklySweepStartExperiences()
                  : await service.disableWeeklySweepStartExperiences();
              ref.invalidate(weeklySweepStartExperiencesStatusProvider);
            case _SweepKind.feedsPolicy:
              value
                  ? await service.enableWeeklySweepFeedsPolicy()
                  : await service.disableWeeklySweepFeedsPolicy();
              ref.invalidate(weeklySweepFeedsPolicyStatusProvider);
            case _SweepKind.edgeUpdate:
              value
                  ? await service.enableWeeklySweepEdgeUpdate()
                  : await service.disableWeeklySweepEdgeUpdate();
              ref.invalidate(weeklySweepEdgeUpdateStatusProvider);
            case _SweepKind.webView2:
              value ? await service.enableWeeklySweepWebView2() : await service.disableWeeklySweepWebView2();
              ref.invalidate(weeklySweepWebView2StatusProvider);
          }
        },
      ),
    );
  }
}
