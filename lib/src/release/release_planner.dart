import '../auth/auth_inspector.dart';
import '../core/config.dart';
import '../pub_api/pub_dev_client.dart';
import '../workspace/models.dart';
import 'release_setup.dart';
import 'release_tracker.dart';

/// Release plan entry for one publishable package.
class PlannedPackageRelease {
  const PlannedPackageRelease({
    required this.wave,
    required this.packageName,
    required this.relativePath,
    required this.localVersion,
    required this.isFirstPublish,
    required this.alreadyPublished,
    required this.gitTag,
    required this.recommendedMode,
    required this.dependsOn,
    this.latestPublishedVersion,
    this.note,
  });

  final int wave;
  final String packageName;
  final String relativePath;
  final String localVersion;
  final String? latestPublishedVersion;
  final bool isFirstPublish;
  final bool alreadyPublished;
  final String gitTag;

  /// `'manual-first-publish'`, `'oidc'`, `'local'`, `'service-account'`,
  /// `'wait-for-running-release'`, or `'skip-already-published'`.
  final String recommendedMode;
  final List<String> dependsOn;
  final String? note;

  Map<String, Object?> toJson() => {
    'wave': wave,
    'package': packageName,
    'relativePath': relativePath,
    'localVersion': localVersion,
    if (latestPublishedVersion != null)
      'latestPublishedVersion': latestPublishedVersion,
    'isFirstPublish': isFirstPublish,
    'alreadyPublished': alreadyPublished,
    'gitTag': gitTag,
    'recommendedMode': recommendedMode,
    'dependsOn': dependsOn,
    if (note != null) 'note': note,
  };
}

/// Complete wave-ordered workspace release plan.
class ReleasePlan {
  const ReleasePlan({
    required this.rootPath,
    required this.workspaceKind,
    required this.hasOidcWorkflow,
    required this.hasCycle,
    required this.dependencyIssues,
    required this.waves,
    required this.packages,
    this.setup,
    this.runs = const [],
    this.warnings = const [],
  });

  final String rootPath;
  final String workspaceKind;
  final bool hasOidcWorkflow;
  final bool hasCycle;
  final List<DependencyIssue> dependencyIssues;
  final List<List<String>> waves;
  final List<PlannedPackageRelease> packages;

  /// Tag pattern and existing publish workflows of the repository.
  final ReleaseSetup? setup;

  /// GitHub runs that the planned tags already started.
  final List<ReleaseRun> runs;
  final List<String> warnings;

  bool get hasActionableReleases => packages.any((p) => !p.alreadyPublished);

  Map<String, Object?> toJson() => {
    'rootPath': rootPath,
    'workspaceKind': workspaceKind,
    'hasOidcWorkflow': hasOidcWorkflow,
    'hasCycle': hasCycle,
    'dependencyIssues': dependencyIssues.map((i) => i.toJson()).toList(),
    'waves': waves,
    if (setup != null) 'setup': setup!.toJson(),
    if (runs.isNotEmpty) 'runs': runs.map((r) => r.toJson()).toList(),
    'warnings': warnings,
    'packages': packages.map((p) => p.toJson()).toList(),
  };
}

/// Computes a wave-ordered release plan combining workspace DAG, auth setup,
/// and live pub.dev versions.
class ReleasePlanner {
  ReleasePlanner({
    required this.pubDevClient,
    required this.authInspector,
    this.releaseTracker,
  });

  final PubDevClient pubDevClient;
  final AuthInspector authInspector;

  /// Looks up GitHub runs; without it the plan does not know about them.
  final ReleaseTracker? releaseTracker;

  /// Builds the exact Git tag for [package] in [workspace].
  static String formatTag(
    WorkspaceInfo workspace,
    PackageInfo package, {
    String? tagPatternOverride,
  }) {
    final version = package.version ?? '0.0.0';
    final pattern =
        tagPatternOverride ??
        (workspace.isMultiPackage
            ? '${package.name}-v{{version}}'
            : 'v{{version}}');
    return pattern
        .replaceAll('{{name}}', package.name)
        .replaceAll('{{version}}', version);
  }

  Future<ReleasePlan> build(
    WorkspaceInfo workspace, {
    List<PackageInfo>? targets,
    PubpilotConfig? config,
    bool skipLiveLookup = false,
  }) async {
    final cfg = config ?? PubpilotConfig.load(workspace.rootPath);
    final auth = await authInspector.inspect(workspaceRoot: workspace.rootPath);
    final hasOidc = auth.oidcWorkflowFiles.isNotEmpty;

    final setup = ReleaseSetup.detect(workspace, cfg);
    final warnings = [...setup.warnings];
    final runs = <String, ReleaseRun?>{};

    final targetSet =
        targets != null ? {for (final t in targets) t.name} : null;
    final byName = {
      for (final pkg in workspace.publishablePackages) pkg.name: pkg,
    };

    final planned = <PlannedPackageRelease>[];
    for (var waveIdx = 0; waveIdx < workspace.publishWaves.length; waveIdx++) {
      final waveNames = workspace.publishWaves[waveIdx];
      for (final name in waveNames) {
        if (targetSet != null && !targetSet.contains(name)) continue;
        final pkg = byName[name];
        if (pkg == null) continue;

        final localVer = pkg.version ?? '0.0.0';
        var isFirst = false;
        var alreadyPub = false;
        String? latestPub;

        if (!skipLiveLookup) {
          try {
            final live = await pubDevClient.getPackage(name, useCache: false);
            if (live == null) {
              isFirst = true;
            } else {
              latestPub = live.latestVersion;
              alreadyPub = live.hasVersion(localVer);
            }
          } on Exception {
            // Keep plan resilient when offline.
          }
        }

        final tag = setup.tagFor(workspace, pkg);
        final workflow = setup.workflowFor(tag);
        if (!skipLiveLookup && !alreadyPub && !runs.containsKey(tag)) {
          runs[tag] = await releaseTracker?.findRun(workspace, setup, tag);
        }
        final run = runs[tag];

        String mode;
        String? note;
        if (alreadyPub) {
          mode = 'skip-already-published';
          note = 'Version $localVer is already live on pub.dev.';
        } else if (isFirst) {
          mode = 'manual-first-publish';
          note =
              'First publish requires manual local `dart pub publish`; '
              'enable OIDC at https://pub.dev/packages/$name/admin afterward.';
        } else if (run != null && run.state.isActive) {
          mode = 'wait-for-running-release';
          note =
              'A release of $tag is already under way: ${run.message} '
              'Do not publish again; follow it with `pubpilot watch`.';
        } else if (cfg.publishMode != 'auto') {
          mode = cfg.publishMode;
        } else if (hasOidc) {
          mode = 'oidc';
          note =
              setup.sharedTag && workflow != null
                  ? 'Released by the one shared tag "$tag" through ${workflow.file}.'
                  : 'Push tag "$tag" to trigger GitHub Actions OIDC publish.';
        } else if (auth.hasPubTokenEnv || auth.hasGcpCredentialsEnv) {
          mode = 'service-account';
        } else {
          mode = 'local';
          note =
              'Publishes locally via `dart pub publish --force` after confirmation.';
        }

        planned.add(
          PlannedPackageRelease(
            wave: waveIdx + 1,
            packageName: pkg.name,
            relativePath: pkg.relativePath,
            localVersion: localVer,
            latestPublishedVersion: latestPub,
            isFirstPublish: isFirst,
            alreadyPublished: alreadyPub,
            gitTag: tag,
            recommendedMode: mode,
            dependsOn: pkg.internalDependencies,
            note: note,
          ),
        );
      }
    }

    final foundRuns = runs.values.whereType<ReleaseRun>().toList();
    for (final run in foundRuns) {
      if (run.state != ReleaseRunState.notStarted && !run.state.isActive) {
        warnings.add('${run.tag}: ${run.message}');
      }
    }

    return ReleasePlan(
      rootPath: workspace.rootPath,
      workspaceKind: workspace.kind.name,
      hasOidcWorkflow: hasOidc,
      hasCycle: workspace.hasCycle,
      dependencyIssues: workspace.dependencyIssues,
      waves: workspace.publishWaves,
      packages: planned,
      setup: setup,
      runs: foundRuns,
      warnings: warnings,
    );
  }
}
