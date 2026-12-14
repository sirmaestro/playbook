import 'dart:io';

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:win32_registry/win32_registry.dart';

import '../../../core/cli_generator/annotations.dart';
import '../../../core/services/win_registry_service.dart';
import '../../../core/trusted_installer/trusted_installer_service.dart';

part 'utilities_service.g.dart';

@CliCommand(name: 'utilities', description: 'Utilities tweaks')
abstract class UtilitiesService() {
  @CliToggle(
    name: 'hibernation',
    status: 'statusHibernation',
    enable: 'enableHibernation',
    disable: 'disableHibernation',
  )
  bool get statusHibernation;
  Future<void> enableHibernation();
  Future<void> disableHibernation();

  @CliToggle(
    name: 'fast-startup',
    status: 'statusFastStartup',
    enable: 'enableFastStartup',
    disable: 'disableFastStartup',
  )
  bool get statusFastStartup;
  Future<void> enableFastStartup();
  Future<void> disableFastStartup();

  @CliToggle(
    name: 'modern-standby',
    status: 'statusModernStandby',
    enable: 'enableModernStandby',
    disable: 'disableModernStandby',
  )
  bool get statusModernStandby;
  Future<void> enableModernStandby();
  Future<void> disableModernStandby();

  @CliToggle(
    name: 'tm-monitoring',
    status: 'statusTMMonitoring',
    enable: 'enableTMMonitoring',
    disable: 'disableTMMonitoring',
  )
  bool get statusTMMonitoring;
  Future<void> enableTMMonitoring();
  Future<void> disableTMMonitoring();

  @CliToggle(
    name: 'usage-reporting',
    status: 'statusUsageReporting',
    enable: 'enableUsageReporting',
    disable: 'disableUsageReporting',
  )
  bool get statusUsageReporting;
  Future<void> enableUsageReporting();
  Future<void> disableUsageReporting();

  /// The weekly `winget upgrade` scheduled task ("WinDebloat Weekly App Update"). The playbook stages
  /// `WEEKLY-UPDATE.ps1` in `%ProgramData%\WinDebloat\Weekly Update`; enabling registers the task for the
  /// signed-in user through that script, disabling deletes the task (the logs stay).
  @CliToggle(
    name: 'weekly-app-updates',
    status: 'statusWeeklyAppUpdates',
    enable: 'enableWeeklyAppUpdates',
    disable: 'disableWeeklyAppUpdates',
  )
  bool get statusWeeklyAppUpdates;
  Future<void> enableWeeklyAppUpdates();
  Future<void> disableWeeklyAppUpdates();

  /// Sweeps folded into the weekly task: one `POSTCLEAN.ps1` pass each, run by `WEEKLY-UPDATE.ps1` after the winget
  /// upgrade. Each is a flag (HKLM\SOFTWARE\WinDebloat\Weekly Update\Sweeps), so the apps and policies can be switched
  /// on separately. They only run while the weekly task is registered. `weekly-sweep-check` reads, never changes.
  @CliToggle(
    name: 'weekly-sweep-teams',
    status: 'statusWeeklySweepTeams',
    enable: 'enableWeeklySweepTeams',
    disable: 'disableWeeklySweepTeams',
  )
  bool get statusWeeklySweepTeams;
  Future<void> enableWeeklySweepTeams();
  Future<void> disableWeeklySweepTeams();

  @CliToggle(
    name: 'weekly-sweep-copilot',
    status: 'statusWeeklySweepCopilot',
    enable: 'enableWeeklySweepCopilot',
    disable: 'disableWeeklySweepCopilot',
  )
  bool get statusWeeklySweepCopilot;
  Future<void> enableWeeklySweepCopilot();
  Future<void> disableWeeklySweepCopilot();

  @CliToggle(
    name: 'weekly-sweep-start-experiences',
    status: 'statusWeeklySweepStartExperiences',
    enable: 'enableWeeklySweepStartExperiences',
    disable: 'disableWeeklySweepStartExperiences',
  )
  bool get statusWeeklySweepStartExperiences;
  Future<void> enableWeeklySweepStartExperiences();
  Future<void> disableWeeklySweepStartExperiences();

  @CliToggle(
    name: 'weekly-sweep-feeds-policy',
    status: 'statusWeeklySweepFeedsPolicy',
    enable: 'enableWeeklySweepFeedsPolicy',
    disable: 'disableWeeklySweepFeedsPolicy',
  )
  bool get statusWeeklySweepFeedsPolicy;
  Future<void> enableWeeklySweepFeedsPolicy();
  Future<void> disableWeeklySweepFeedsPolicy();

  @CliToggle(
    name: 'weekly-sweep-edge-update',
    status: 'statusWeeklySweepEdgeUpdate',
    enable: 'enableWeeklySweepEdgeUpdate',
    disable: 'disableWeeklySweepEdgeUpdate',
  )
  bool get statusWeeklySweepEdgeUpdate;
  Future<void> enableWeeklySweepEdgeUpdate();
  Future<void> disableWeeklySweepEdgeUpdate();

  @CliToggle(
    name: 'weekly-sweep-webview2',
    status: 'statusWeeklySweepWebView2',
    enable: 'enableWeeklySweepWebView2',
    disable: 'disableWeeklySweepWebView2',
  )
  bool get statusWeeklySweepWebView2;
  Future<void> enableWeeklySweepWebView2();
  Future<void> disableWeeklySweepWebView2();

  /// Prints whether a target has drifted (app or policy back, WebView2 outdated): `teams`, `copilot`,
  /// `start-experiences`, `feeds-policy`, `edge-update`, `webview2` or `all`. Read-only.
  @CliAction(name: 'weekly-sweep-check', run: 'checkWeeklySweep')
  Future<void> checkWeeklySweep(String target);
}

class const UtilitiesServiceImpl() implements UtilitiesService {
  static const String _weeklyTaskName = 'WinDebloat Weekly App Update';
  static const String _weeklyTaskTreeKey =
      r'SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\TaskCache\Tree\WinDebloat Weekly App Update';

  static const String _sweepKey = r'SOFTWARE\WinDebloat\Weekly Update\Sweeps';
  static const String _sweepRootKey = r'SOFTWARE\WinDebloat\Weekly Update';
  // POSTCLEAN.ps1 target names, as the script's -Target takes them.
  static const List<String> _sweepTargets = [
    'Teams',
    'Copilot',
    'StartExperiences',
    'FeedsPolicy',
    'EdgeUpdate',
    'WebView2',
  ];

  static bool _sweepOn(String target) =>
      WinRegistryService.readInt(LOCAL_MACHINE, _sweepKey, target) == 1;

  static Future<void> _setSweep(String target, {required bool on}) =>
      WinRegistryService.writeRegistryValue<int>(LOCAL_MACHINE, _sweepKey, target, on ? 1 : 0);

  static String get _programData => Platform.environment['ProgramData'] ?? r'C:\ProgramData';

  static String get _weeklyScriptPath {
    final String programData = Platform.environment['ProgramData'] ?? r'C:\ProgramData';
    return '$programData\\WinDebloat\\Weekly Update\\WEEKLY-UPDATE.ps1';
  }

  @override
  bool get statusHibernation {
    return WinRegistryService.readInt(
          LOCAL_MACHINE,
          r'SYSTEM\ControlSet001\Control\Power',
          'HibernateEnabled',
        ) ==
        1;
  }

  @override
  Future<void> enableHibernation() async {
    await Future.wait([
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'Software\Policies\Microsoft\Windows\System',
        'ShowHibernateOption',
        1,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Control\Power',
        'HibernateEnabled',
        1,
      ),
      shell.run(r'''
powercfg -h on
powercfg /h /type full
'''),
    ]);
  }

  @override
  Future<void> disableHibernation() async {
    await Future.wait([
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'Software\Policies\Microsoft\Windows\System',
        'ShowHibernateOption',
        0,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Control\Power',
        'HibernateEnabled',
        0,
      ),
      shell.run(r'''
powercfg -h off
'''),
    ]);
  }

  // int? get statusHibernationMode {
  //   return await WinRegistryService.readInt(LOCAL_MACHINE,
  //       r'System\ControlSet001\Control\Power', 'HiberFileType');
  // }

  // Future<void> setHibernateModeReduced() async {
  //   await shell.run('powercfg /h /type reduced');
  // }

  // Future<void> setHibernateModeFull() async {
  //   await shell.run('powercfg /h /type full');
  // }

  @override
  bool get statusFastStartup {
    return WinRegistryService.readInt(
          LOCAL_MACHINE,
          r'System\ControlSet001\Control\Session Manager\Power',
          'HiberbootEnabled',
        ) ==
        1;
  }

  @override
  Future<void> enableFastStartup() async {
    await Future.wait([
      enableHibernation(),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'System\ControlSet001\Control\Session Manager\Power',
        'HiberbootEnabled',
        1,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'Software\Policies\Microsoft\Windows\System',
        'HiberbootEnabled',
        1,
      ),
    ]);
  }

  @override
  Future<void> disableFastStartup() async {
    await Future.wait([
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'System\ControlSet001\Control\Session Manager\Power',
        'HiberbootEnabled',
        0,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'Software\Policies\Microsoft\Windows\System',
        'HiberbootEnabled',
        0,
      ),
    ]);
  }

  @override
  bool get statusModernStandby {
    return WinRegistryService.readInt(
          LOCAL_MACHINE,
          r'System\CurrentControlSet\Control\Power',
          'PlatformAoAcOverride',
        ) !=
        0;
  }

  @override
  Future<void> enableModernStandby() {
    return WinRegistryService.deleteValue(
      LOCAL_MACHINE,
      r'System\CurrentControlSet\Control\Power',
      'PlatformAoAcOverride',
    );
  }

  @override
  Future<void> disableModernStandby() {
    return WinRegistryService.writeRegistryValue(
      LOCAL_MACHINE,
      r'System\CurrentControlSet\Control\Power',
      'PlatformAoAcOverride',
      0,
    );
  }

  @override
  bool get statusTMMonitoring {
    return WinRegistryService.readInt(
              LOCAL_MACHINE,
              r'SYSTEM\ControlSet001\Services\GraphicsPerfSvc',
              'Start',
            ) ==
            2 &&
        WinRegistryService.readInt(LOCAL_MACHINE, r'SYSTEM\ControlSet001\Services\Ndu', 'Start') ==
            2;
  }

  @override
  Future<void> enableTMMonitoring() async {
    await Future.wait([
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Services\GraphicsPerfSvc',
        'Start',
        2,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Services\Ndu',
        'Start',
        2,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Services\DPS',
        'Start',
        2,
      ),
    ]);
  }

  @override
  Future<void> disableTMMonitoring() async {
    await Future.wait([
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Services\GraphicsPerfSvc',
        'Start',
        4,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Services\Ndu',
        'Start',
        4,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Services\DPS',
        'Start',
        4,
      ),
    ]);
  }

  @override
  bool get statusUsageReporting {
    return WinRegistryService.readInt(
          LOCAL_MACHINE,
          r'SYSTEM\ControlSet001\Services\DPS',
          'Start',
        ) !=
        4;
  }

  @override
  Future<void> enableUsageReporting() async {
    await Future.wait([
      TrustedInstallerServiceImpl().executeCommand('wevtutil', [
        'sl',
        'Microsoft-Windows-SleepStudy/Diagnostic',
        '/q:true',
      ]),
      TrustedInstallerServiceImpl().executeCommand('wevtutil', [
        'sl',
        'Microsoft-Windows-Kernel-Processor-Power/Diagnostic',
        '/q:true',
      ]),
      TrustedInstallerServiceImpl().executeCommand('wevtutil', [
        'sl',
        'Microsoft-Windows-UserModePowerService/Diagnostic',
        '/q:true',
      ]),
      WinRegistryService.deleteValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Control\Session Manager\Power',
        'SleepStudyDisabled',
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Services\DPS',
        'Start',
        2,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Services\diagsvc',
        'Start',
        2,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Services\WdiServiceHost',
        'Start',
        2,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Services\WdiSystemHost',
        'Start',
        2,
      ),
    ]);
  }

  @override
  Future<void> disableUsageReporting() async {
    await Future.wait([
      TrustedInstallerServiceImpl().executeCommand('wevtutil', [
        'sl',
        'Microsoft-Windows-SleepStudy/Diagnostic',
        '/q:false',
      ]),
      TrustedInstallerServiceImpl().executeCommand('wevtutil', [
        'sl',
        'Microsoft-Windows-Kernel-Processor-Power/Diagnostic',
        '/q:false',
      ]),
      TrustedInstallerServiceImpl().executeCommand('wevtutil', [
        'sl',
        'Microsoft-Windows-UserModePowerService/Diagnostic',
        '/q:false',
      ]),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Control\Session Manager\Power',
        'SleepStudyDisabled',
        1,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Services\DPS',
        'Start',
        4,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Services\diagsvc',
        'Start',
        4,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Services\WdiServiceHost',
        'Start',
        4,
      ),
      WinRegistryService.writeRegistryValue(
        LOCAL_MACHINE,
        r'SYSTEM\ControlSet001\Services\WdiSystemHost',
        'Start',
        4,
      ),
    ]);
  }

  @override
  bool get statusWeeklyAppUpdates {
    // Task Scheduler keeps one key per task under TaskCache\Tree, so this needs no process.
    return WinRegistryService.keyExists(LOCAL_MACHINE, _weeklyTaskTreeKey);
  }

  @override
  Future<void> enableWeeklyAppUpdates() async {
    final String script = _weeklyScriptPath;
    if (!File(script).existsSync()) {
      throw FileSystemException(
        'The weekly update script is missing. Apply the WinDebloat playbook first; it stages the script.',
        script,
      );
    }
    final ProcessResult result = await Process.run('powershell.exe', [
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      script,
      '-Register',
    ]);
    if (result.exitCode != 0) {
      throw ProcessException(
        'powershell.exe',
        [script, '-Register'],
        '${result.stdout}${result.stderr}'.trim(),
        result.exitCode,
      );
    }
  }

  @override
  Future<void> disableWeeklyAppUpdates() async {
    if (!statusWeeklyAppUpdates) return;
    final ProcessResult result = await Process.run('schtasks.exe', [
      '/Delete',
      '/TN',
      _weeklyTaskName,
      '/F',
    ]);
    if (result.exitCode != 0) {
      throw ProcessException(
        'schtasks.exe',
        ['/Delete', '/TN', _weeklyTaskName, '/F'],
        '${result.stdout}${result.stderr}'.trim(),
        result.exitCode,
      );
    }
  }

  @override
  bool get statusWeeklySweepTeams => _sweepOn('Teams');
  @override
  Future<void> enableWeeklySweepTeams() => _setSweep('Teams', on: true);
  @override
  Future<void> disableWeeklySweepTeams() => _setSweep('Teams', on: false);

  @override
  bool get statusWeeklySweepCopilot => _sweepOn('Copilot');
  @override
  Future<void> enableWeeklySweepCopilot() => _setSweep('Copilot', on: true);
  @override
  Future<void> disableWeeklySweepCopilot() => _setSweep('Copilot', on: false);

  @override
  bool get statusWeeklySweepStartExperiences => _sweepOn('StartExperiences');
  @override
  Future<void> enableWeeklySweepStartExperiences() => _setSweep('StartExperiences', on: true);
  @override
  Future<void> disableWeeklySweepStartExperiences() => _setSweep('StartExperiences', on: false);

  @override
  bool get statusWeeklySweepFeedsPolicy => _sweepOn('FeedsPolicy');
  @override
  Future<void> enableWeeklySweepFeedsPolicy() => _setSweep('FeedsPolicy', on: true);
  @override
  Future<void> disableWeeklySweepFeedsPolicy() => _setSweep('FeedsPolicy', on: false);

  @override
  bool get statusWeeklySweepEdgeUpdate => _sweepOn('EdgeUpdate');
  @override
  Future<void> enableWeeklySweepEdgeUpdate() => _setSweep('EdgeUpdate', on: true);
  @override
  Future<void> disableWeeklySweepEdgeUpdate() => _setSweep('EdgeUpdate', on: false);

  @override
  bool get statusWeeklySweepWebView2 => _sweepOn('WebView2');
  @override
  Future<void> enableWeeklySweepWebView2() => _setSweep('WebView2', on: true);
  @override
  Future<void> disableWeeklySweepWebView2() => _setSweep('WebView2', on: false);

  @override
  Future<void> checkWeeklySweep(String target) async {
    final String wanted = target.toLowerCase().replaceAll('-', '');
    final List<String> names = wanted == 'all'
        ? _sweepTargets
        : _sweepTargets.where((n) => n.toLowerCase() == wanted).toList();
    if (names.isEmpty) {
      throw ArgumentError.value(
        target,
        'target',
        'Unknown target. Use teams, copilot, start-experiences, feeds-policy, edge-update, webview2 or all.',
      );
    }
    // The weekly folder holds the staged copy; the one the playbook's own tasks use is the fallback.
    final List<String> candidates = [
      '$_programData\\WinDebloat\\Weekly Update\\POSTCLEAN.ps1',
      '$_programData\\WinDebloat\\Post-Clean\\POSTCLEAN.ps1',
    ];
    final String script = candidates.firstWhere(
      (p) => File(p).existsSync(),
      orElse: () => throw FileSystemException(
        'POSTCLEAN.ps1 is missing. Apply the WinDebloat playbook first; it stages the script.',
        candidates.first,
      ),
    );
    final bool tasksOff =
        WinRegistryService.readInt(LOCAL_MACHINE, _sweepRootKey, 'EdgeUpdateDisableTasks') == 1;
    for (final String name in names) {
      final List<String> args = [
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        script,
        '-Target',
        name,
        '-Check',
        if (tasksOff && (name == 'EdgeUpdate' || name == 'WebView2')) '-DisableTasks',
      ];
      final ProcessResult result = await Process.run('powershell.exe', args);
      // POSTCLEAN.ps1 -Check: exit 0 = clean, 10 = drifted.
      final String verdict = switch (result.exitCode) {
        0 => 'clean',
        10 => 'drifted',
        _ => 'error (exit ${result.exitCode}) ${result.stdout}${result.stderr}'.trim(),
      };
      stdout.writeln('$name: $verdict (weekly sweep ${_sweepOn(name) ? 'on' : 'off'})');
    }
  }
}

@Riverpod(keepAlive: true)
UtilitiesService utilitiesService(Ref ref) {
  return const UtilitiesServiceImpl();
}

@riverpod
bool hibernationStatus(Ref ref) {
  return ref.watch(utilitiesServiceProvider).statusHibernation;
}

@riverpod
bool fastStartupStatus(Ref ref) {
  return ref.watch(utilitiesServiceProvider).statusFastStartup;
}

@riverpod
bool statusModernStandbyStatus(Ref ref) {
  return ref.watch(utilitiesServiceProvider).statusModernStandby;
}

@riverpod
bool tmMonitoringStatus(Ref ref) {
  return ref.watch(utilitiesServiceProvider).statusTMMonitoring;
}

@riverpod
bool usageReportingStatus(Ref ref) {
  return ref.watch(utilitiesServiceProvider).statusUsageReporting;
}

@riverpod
bool weeklyAppUpdatesStatus(Ref ref) {
  return ref.watch(utilitiesServiceProvider).statusWeeklyAppUpdates;
}

@riverpod
bool weeklySweepTeamsStatus(Ref ref) {
  return ref.watch(utilitiesServiceProvider).statusWeeklySweepTeams;
}

@riverpod
bool weeklySweepCopilotStatus(Ref ref) {
  return ref.watch(utilitiesServiceProvider).statusWeeklySweepCopilot;
}

@riverpod
bool weeklySweepStartExperiencesStatus(Ref ref) {
  return ref.watch(utilitiesServiceProvider).statusWeeklySweepStartExperiences;
}

@riverpod
bool weeklySweepFeedsPolicyStatus(Ref ref) {
  return ref.watch(utilitiesServiceProvider).statusWeeklySweepFeedsPolicy;
}

@riverpod
bool weeklySweepEdgeUpdateStatus(Ref ref) {
  return ref.watch(utilitiesServiceProvider).statusWeeklySweepEdgeUpdate;
}

@riverpod
bool weeklySweepWebView2Status(Ref ref) {
  return ref.watch(utilitiesServiceProvider).statusWeeklySweepWebView2;
}
