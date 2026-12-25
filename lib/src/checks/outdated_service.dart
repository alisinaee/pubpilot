import 'dart:convert';

import '../core/exceptions.dart';
import '../core/process_runner.dart';
import '../workspace/models.dart';

/// One outdated or flagged dependency entry parsed from `pub outdated --json`.
class OutdatedPackageItem {
  const OutdatedPackageItem({
    required this.name,
    required this.kind,
    required this.isDiscontinued,
    required this.isCurrentRetracted,
    required this.isCurrentAffectedByAdvisory,
    this.currentVersion,
    this.upgradableVersion,
    this.resolvableVersion,
    this.latestVersion,
  });

  final String name;

  /// `'direct'`, `'dev'`, `'transitive'`, or `'overridden'`.
  final String kind;
  final String? currentVersion;
  final String? upgradableVersion;
  final String? resolvableVersion;
  final String? latestVersion;
  final bool isDiscontinued;
  final bool isCurrentRetracted;
  final bool isCurrentAffectedByAdvisory;

  bool get hasRisk =>
      isDiscontinued || isCurrentRetracted || isCurrentAffectedByAdvisory;

  bool get hasUpdate =>
      latestVersion != null &&
      currentVersion != null &&
      latestVersion != currentVersion;

  bool get isResolvableUpgrade =>
      resolvableVersion != null &&
      currentVersion != null &&
      resolvableVersion != currentVersion;

  bool get isMajorBehind {
    if (!hasUpdate) return false;
    final curMajor = int.tryParse(currentVersion!.split('.').first);
    final latMajor = int.tryParse(latestVersion!.split('.').first);
    return curMajor != null && latMajor != null && latMajor > curMajor;
  }

  Map<String, Object?> toJson() => {
    'name': name,
    'kind': kind,
    if (currentVersion != null) 'current': currentVersion,
    if (upgradableVersion != null) 'upgradable': upgradableVersion,
    if (resolvableVersion != null) 'resolvable': resolvableVersion,
    if (latestVersion != null) 'latest': latestVersion,
    'isDiscontinued': isDiscontinued,
    'isCurrentRetracted': isCurrentRetracted,
    'isCurrentAffectedByAdvisory': isCurrentAffectedByAdvisory,
    'hasUpdate': hasUpdate,
    'isMajorBehind': isMajorBehind,
  };
}

/// Outdated dependency audit report for one workspace or package root.
class OutdatedReport {
  const OutdatedReport({
    required this.packageName,
    required this.workingDirectory,
    required this.tool,
    required this.packages,
    this.rawError,
  });

  final String packageName;
  final String workingDirectory;
  final String tool;
  final List<OutdatedPackageItem> packages;
  final String? rawError;

  int get riskCount => packages.where((p) => p.hasRisk).length;
  int get directOutdatedCount =>
      packages
          .where((p) => (p.kind == 'direct' || p.kind == 'dev') && p.hasUpdate)
          .length;
  int get transitiveOutdatedCount =>
      packages.where((p) => p.kind == 'transitive' && p.hasUpdate).length;

  Map<String, Object?> toJson() => {
    'package': packageName,
    'workingDirectory': workingDirectory,
    'tool': tool,
    'count': packages.length,
    'directOutdatedCount': directOutdatedCount,
    'transitiveOutdatedCount': transitiveOutdatedCount,
    'riskCount': riskCount,
    if (rawError != null) 'error': rawError,
    'packages': packages.map((p) => p.toJson()).toList(),
  };
}

/// Wraps `dart pub outdated --json` / `flutter pub outdated --json` to flag
/// stale dependencies, discontinued packages, retracted versions, and OSV
/// security advisories.
class OutdatedService {
  const OutdatedService({this.processRunner = const SystemProcessRunner()});

  final ProcessRunner processRunner;

  /// Audits outdated dependencies for [workspace] (or a single [package]).
  Future<OutdatedReport> check({
    required WorkspaceInfo workspace,
    PackageInfo? package,
    bool includeTransitive = true,
    bool directOnly = false,
  }) async {
    final targetDir =
        package != null && workspace.kind == WorkspaceKind.single
            ? package.path
            : (package != null ? package.path : workspace.rootPath);
    final label = package?.name ?? workspace.publishablePackages.first.name;
    final useFlutter =
        package?.isFlutter ??
        workspace.publishablePackages.any((pkg) => pkg.isFlutter);
    final tool = useFlutter ? 'flutter' : 'dart';

    final res = await processRunner.run(
      tool,
      const ['pub', 'outdated', '--json'],
      workingDirectory: targetDir,
      timeout: const Duration(minutes: 2),
    );
    if (!res.ok) {
      throw PubpilotException(
        '`$tool pub outdated --json` failed (exit ${res.exitCode}): '
        '${res.combinedOutput}',
      );
    }

    final items = parseJson(res.stdout);
    final filtered =
        items.where((item) {
          if (directOnly) {
            return item.kind == 'direct' || item.kind == 'dev';
          }
          if (!includeTransitive && item.kind == 'transitive') {
            return false;
          }
          return true;
        }).toList();

    return OutdatedReport(
      packageName: label,
      workingDirectory: targetDir,
      tool: tool,
      packages: filtered,
    );
  }

  /// Parses JSON output emitted by `dart pub outdated --json`.
  static List<OutdatedPackageItem> parseJson(String stdout) {
    final trimmed = stdout.trim();
    if (trimmed.isEmpty) return const [];
    final start = trimmed.indexOf('{');
    if (start < 0) return const [];

    Object? decoded;
    try {
      decoded = jsonDecode(trimmed.substring(start));
    } on FormatException {
      throw const PubpilotException(
        'Could not parse JSON output from `pub outdated --json`.',
      );
    }
    if (decoded is! Map<String, Object?>) return const [];
    final rawPackages = decoded['packages'];
    if (rawPackages is! List) return const [];

    String? verOf(Object? node) {
      if (node is Map<String, Object?>) {
        return node['version']?.toString();
      }
      return null;
    }

    final out = <OutdatedPackageItem>[];
    for (final entry in rawPackages) {
      if (entry is! Map<String, Object?>) continue;
      final name = entry['package']?.toString();
      if (name == null || name.isEmpty) continue;
      out.add(
        OutdatedPackageItem(
          name: name,
          kind: entry['kind']?.toString() ?? 'transitive',
          currentVersion: verOf(entry['current']),
          upgradableVersion: verOf(entry['upgradable']),
          resolvableVersion: verOf(entry['resolvable']),
          latestVersion: verOf(entry['latest']),
          isDiscontinued: entry['isDiscontinued'] == true,
          isCurrentRetracted: entry['isCurrentRetracted'] == true,
          isCurrentAffectedByAdvisory:
              entry['isCurrentAffectedByAdvisory'] == true,
        ),
      );
    }
    return out;
  }
}
