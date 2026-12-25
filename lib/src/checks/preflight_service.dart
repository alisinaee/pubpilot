import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';

import '../core/config.dart';
import '../core/process_runner.dart';
import '../pub_api/models.dart';
import '../pub_api/pub_dev_client.dart';
import '../release/release_setup.dart';
import '../release/release_tracker.dart';
import '../workspace/models.dart';
import 'dry_run_parser.dart';
import 'pana_runner.dart';

/// Status of an individual pre-flight gate.
class CheckItem {
  const CheckItem({
    required this.id,
    required this.title,
    required this.status,
    required this.message,
    this.details,
  });

  final String id;
  final String title;

  /// `'pass'`, `'warn'`, `'fail'`, or `'skip'`.
  final String status;
  final String message;
  final Map<String, Object?>? details;

  bool get isFailure => status == 'fail';
  bool get isWarning => status == 'warn';

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'status': status,
    'message': message,
    if (details != null) 'details': details,
  };
}

/// Complete pre-publish readiness report for a single package.
class PackagePreflightReport {
  const PackagePreflightReport({
    required this.packageName,
    required this.version,
    required this.ready,
    required this.isFirstPublish,
    required this.checks,
    required this.blockers,
    required this.warnings,
    required this.nextActions,
    this.latestPublishedVersion,
    this.dryRun,
    this.score,
  });

  final String packageName;
  final String? version;
  final bool ready;
  final bool isFirstPublish;
  final String? latestPublishedVersion;
  final List<CheckItem> checks;
  final List<String> blockers;
  final List<String> warnings;
  final List<String> nextActions;
  final DryRunResult? dryRun;
  final PackageScoreResult? score;

  Map<String, Object?> toJson() => {
    'package': packageName,
    'version': version,
    'ready': ready,
    'isFirstPublish': isFirstPublish,
    if (latestPublishedVersion != null)
      'latestPublishedVersion': latestPublishedVersion,
    'blockerCount': blockers.length,
    'warningCount': warnings.length,
    'blockers': blockers,
    'warnings': warnings,
    'nextActions': nextActions,
    'checks': checks.map((c) => c.toJson()).toList(),
    if (dryRun != null) 'dryRun': dryRun!.toJson(),
    if (score != null) 'score': score!.toJson(),
  };
}

/// Aggregated pre-flight result across one or more workspace packages.
class WorkspacePreflightReport {
  const WorkspacePreflightReport({
    required this.rootPath,
    required this.ready,
    required this.packages,
  });

  final String rootPath;
  final bool ready;
  final List<PackagePreflightReport> packages;

  Map<String, Object?> toJson() => {
    'rootPath': rootPath,
    'ready': ready,
    'packageCount': packages.length,
    'readyCount': packages.where((p) => p.ready).length,
    'packages': packages.map((p) => p.toJson()).toList(),
  };
}

/// Options controlling pre-flight gate execution.
class PreflightOptions {
  const PreflightOptions({
    this.allowDirty = false,
    this.skipTests = false,
    this.skipDryRun = false,
    this.skipLiveCheck = false,
    this.skipScore = false,
    this.requirePana = false,
    this.minScore,
  });

  final bool allowDirty;
  final bool skipTests;
  final bool skipDryRun;
  final bool skipLiveCheck;
  final bool skipScore;
  final bool requirePana;
  final int? minScore;
}

/// Runs the full pre-publish gate suite for one or all workspace packages.
class PreflightService {
  PreflightService({
    required this.pubDevClient,
    this.processRunner = const SystemProcessRunner(),
    DryRunParser? dryRunParser,
    PanaRunner? panaRunner,
    this.releaseTracker,
  }) : _dryRunParser =
           dryRunParser ?? DryRunParser(processRunner: processRunner),
       _panaRunner = panaRunner ?? PanaRunner(processRunner: processRunner);

  final PubDevClient pubDevClient;
  final ProcessRunner processRunner;

  /// Looks up GitHub runs, to notice a release that is already under way.
  final ReleaseTracker? releaseTracker;
  final DryRunParser _dryRunParser;
  final PanaRunner _panaRunner;

  Future<WorkspacePreflightReport> runWorkspace(
    WorkspaceInfo workspace, {
    required List<PackageInfo> targets,
    PubpilotConfig? config,
    PreflightOptions options = const PreflightOptions(),
  }) async {
    final cfg = config ?? PubpilotConfig.load(workspace.rootPath);
    final gitCheck = await _checkGitClean(
      workspace.rootPath,
      allowDirty: options.allowDirty || !cfg.requireCleanGit,
    );

    final setup = ReleaseSetup.detect(workspace, cfg);
    final tagChecks = <String, CheckItem>{};

    final reports = <PackagePreflightReport>[];
    for (final pkg in targets) {
      final tag = setup.tagFor(workspace, pkg);
      tagChecks[tag] ??= await _checkReleaseTag(workspace, setup, tag, options);
      reports.add(
        await runPackage(
          workspace,
          pkg,
          config: cfg,
          options: options,
          precomputedGitCheck: gitCheck,
          precomputedTagCheck: tagChecks[tag],
        ),
      );
    }

    return WorkspacePreflightReport(
      rootPath: workspace.rootPath,
      ready: reports.isNotEmpty && reports.every((r) => r.ready),
      packages: reports,
    );
  }

  Future<PackagePreflightReport> runPackage(
    WorkspaceInfo workspace,
    PackageInfo package, {
    PubpilotConfig? config,
    PreflightOptions options = const PreflightOptions(),
    CheckItem? precomputedGitCheck,
    CheckItem? precomputedTagCheck,
  }) async {
    final cfg = config ?? PubpilotConfig.load(workspace.rootPath);
    final checks = <CheckItem>[];
    final blockers = <String>[];
    final warnings = <String>[];
    final nextActions = <String>[];

    void record(CheckItem item) {
      checks.add(item);
      if (item.isFailure) blockers.add('[${item.id}] ${item.message}');
      if (item.isWarning) warnings.add('[${item.id}] ${item.message}');
    }

    // 1. Git clean check
    final gitCheck =
        precomputedGitCheck ??
        await _checkGitClean(
          workspace.rootPath,
          allowDirty: options.allowDirty || !cfg.requireCleanGit,
        );
    record(gitCheck);

    // 2. Pubspec metadata & version validity
    record(_checkPubspec(package));

    // 3. Workspace dependency graph & sibling constraints
    record(_checkWorkspaceDeps(workspace, package));

    // 4. CHANGELOG check
    if (cfg.requireChangelog) {
      record(_checkChangelog(package));
    } else {
      record(
        const CheckItem(
          id: 'changelog',
          title: 'CHANGELOG entry',
          status: 'skip',
          message: 'Skipped by configuration (require_changelog: false).',
        ),
      );
    }

    // 5. Formatting check
    final formatCheck = await _checkFormat(package);
    record(formatCheck);

    // 6. Static analysis check
    final analyzeCheck = await _checkAnalyze(package);
    record(analyzeCheck);

    // 7. Unit tests
    if (options.skipTests) {
      record(
        const CheckItem(
          id: 'tests',
          title: 'Package tests',
          status: 'skip',
          message: 'Skipped via --skip-tests.',
        ),
      );
    } else {
      record(await _checkTests(package));
    }

    // 8. `dart pub publish --dry-run`
    DryRunResult? dryRun;
    if (options.skipDryRun) {
      record(
        const CheckItem(
          id: 'dry_run',
          title: 'pub publish --dry-run',
          status: 'skip',
          message: 'Skipped via --skip-dry-run.',
        ),
      );
    } else {
      dryRun = await _dryRunParser.run(package);
      if (!dryRun.passed) {
        final msg =
            dryRun.errors.isNotEmpty
                ? dryRun.errors.join(' | ')
                : 'pub publish --dry-run failed (exit ${dryRun.exitCode}).';
        record(
          CheckItem(
            id: 'dry_run',
            title: 'pub publish --dry-run',
            status: 'fail',
            message: msg,
            details: dryRun.toJson(),
          ),
        );
      } else if (dryRun.warnings.isNotEmpty) {
        record(
          CheckItem(
            id: 'dry_run',
            title: 'pub publish --dry-run',
            status: 'warn',
            message:
                'Passed with ${dryRun.warnings.length} warning(s): '
                '${dryRun.warnings.first}',
            details: dryRun.toJson(),
          ),
        );
      } else {
        record(
          CheckItem(
            id: 'dry_run',
            title: 'pub publish --dry-run',
            status: 'pass',
            message: 'Passed cleanly (${dryRun.includedFiles.length} file(s)).',
          ),
        );
      }
    }

    // 9. Pana / static readiness score
    PackageScoreResult? score;
    final minScore = options.minScore ?? cfg.minPanaScore;
    if (options.skipScore) {
      record(
        const CheckItem(
          id: 'score',
          title: 'pub.dev score check',
          status: 'skip',
          message: 'Skipped via --skip-score.',
        ),
      );
    } else {
      score = await _panaRunner.evaluate(
        package,
        formatPassed: !formatCheck.isFailure,
        analyzePassed: !analyzeCheck.isFailure,
        allowStaticFallback: !options.requirePana,
      );
      if (options.requirePana && !score.panaInstalled) {
        record(
          const CheckItem(
            id: 'score',
            title: 'pub.dev score check',
            status: 'fail',
            message:
                'pana is required (--require-pana) but not installed. '
                'Install with: dart pub global activate pana',
          ),
        );
      } else if (minScore != null && score.grantedPoints < minScore) {
        record(
          CheckItem(
            id: 'score',
            title: 'pub.dev score check',
            status: 'fail',
            message:
                'Score ${score.grantedPoints}/${score.maxPoints} (${score.source}) '
                'is below minimum threshold $minScore.',
          ),
        );
      } else {
        final complete = score.grantedPoints >= score.maxPoints;
        final fixes = score.recommendations.where((r) => !r.contains('`pana`'));
        record(
          CheckItem(
            id: 'score',
            title: 'pub.dev score check',
            status: score.panaInstalled && complete ? 'pass' : 'warn',
            message: [
              'Score ${score.grantedPoints}/${score.maxPoints} via ${score.source}'
                  '${score.panaInstalled ? '.' : ' (install `pana` for exact official scoring).'}',
              if (!complete)
                'Fix before the release, a published version cannot change:',
              ...fixes,
            ].join(' '),
          ),
        );
      }
    }

    // 10. Live pub.dev existence & duplicate-version guard
    var isFirstPublish = false;
    String? latestPublished;
    if (options.skipLiveCheck) {
      record(
        const CheckItem(
          id: 'pub_dev_live',
          title: 'Live pub.dev check',
          status: 'skip',
          message: 'Skipped via --skip-live-check.',
        ),
      );
    } else {
      try {
        final PubPackageInfo? live = await pubDevClient.getPackage(
          package.name,
          useCache: false,
        );
        if (live == null) {
          isFirstPublish = true;
          record(
            CheckItem(
              id: 'pub_dev_live',
              title: 'Live pub.dev check',
              status: 'warn',
              message:
                  '"${package.name}" is not yet on pub.dev (first publish). '
                  'v1 must be published manually via `dart pub publish`; '
                  'GitHub OIDC / GCP automated publishing can be enabled afterward.',
            ),
          );
          nextActions.add(
            'First publish: run local `dart pub publish` once, then open '
            'https://pub.dev/packages/${package.name}/admin to enable OIDC.',
          );
        } else {
          latestPublished = live.latestVersion;
          final localVer = package.version;
          if (localVer != null && live.hasVersion(localVer)) {
            record(
              CheckItem(
                id: 'pub_dev_live',
                title: 'Live pub.dev check',
                status: 'fail',
                message:
                    'Version $localVer of "${package.name}" is ALREADY published '
                    'on pub.dev (latest: $latestPublished). Bump the version first.',
              ),
            );
            nextActions.add('Bump version with: pubpilot bump patch --apply');
          } else if (localVer != null && latestPublished.isNotEmpty) {
            final cmp = _compareSemver(localVer, latestPublished);
            if (cmp != null && cmp <= 0) {
              record(
                CheckItem(
                  id: 'pub_dev_live',
                  title: 'Live pub.dev check',
                  status: 'warn',
                  message:
                      'Local version $localVer is not greater than latest '
                      'published version $latestPublished.',
                ),
              );
            } else {
              record(
                CheckItem(
                  id: 'pub_dev_live',
                  title: 'Live pub.dev check',
                  status: 'pass',
                  message:
                      'Ready to upgrade "${package.name}" from $latestPublished -> $localVer.',
                ),
              );
            }
          }
        }
      } on Exception catch (e) {
        record(
          CheckItem(
            id: 'pub_dev_live',
            title: 'Live pub.dev check',
            status: 'warn',
            message: 'Could not reach pub.dev API: $e',
          ),
        );
      }
    }

    // 11. Release tag & GitHub run
    final tagCheck =
        precomputedTagCheck ??
        await () {
          final setup = ReleaseSetup.detect(workspace, cfg);
          final tag = setup.tagFor(workspace, package);
          return _checkReleaseTag(workspace, setup, tag, options);
        }();
    record(tagCheck);
    if (tagCheck.isFailure) {
      nextActions.add('Follow the running release with: pubpilot watch');
    }

    final ready = blockers.isEmpty;
    if (ready && nextActions.isEmpty) {
      nextActions.add(
        isFirstPublish
            ? 'Ready for manual first publish: `pubpilot publish ${package.name} --mode local --confirm`'
            : 'Ready to release: run `pubpilot plan` or `pubpilot publish '
                '${ReleaseSetup.detect(workspace, cfg).sharedTag ? '' : '${package.name} '}--confirm`.',
      );
    }

    return PackagePreflightReport(
      packageName: package.name,
      version: package.version,
      ready: ready,
      isFirstPublish: isFirstPublish,
      latestPublishedVersion: latestPublished,
      checks: checks,
      blockers: blockers,
      warnings: warnings,
      nextActions: nextActions,
      dryRun: dryRun,
      score: score,
    );
  }

  /// Fails when a release of [tag] is already running or waiting, so nobody
  /// publishes the same version twice.
  Future<CheckItem> _checkReleaseTag(
    WorkspaceInfo workspace,
    ReleaseSetup setup,
    String tag,
    PreflightOptions options,
  ) async {
    CheckItem item(String status, String message, [ReleaseRun? run]) =>
        CheckItem(
          id: 'release_tag',
          title: 'Release tag & GitHub run',
          status: status,
          message: message,
          details: run == null ? null : {'run': run.toJson()},
        );

    final run =
        options.skipLiveCheck
            ? null
            : await releaseTracker?.findRun(workspace, setup, tag);
    if (run != null && run.state.isActive) {
      return item(
        'fail',
        'A release of $tag is already under way. ${run.message} '
            'Do not publish again.${run.url == null ? '' : ' See ${run.url}'}',
        run,
      );
    }
    final problems = [
      ...setup.warnings,
      if (run != null && run.state == ReleaseRunState.unknown) run.message,
      if (run != null &&
          (run.state.isBroken || run.state == ReleaseRunState.done))
        'Tag $tag was already released once. ${run.message} Pushing the same '
            'tag again starts nothing. See ${run.url}',
    ];
    if (problems.isNotEmpty) return item('warn', problems.join(' '), run);

    final workflow = setup.workflowFor(tag);
    if (workflow == null) {
      return item('skip', 'No tag-triggered publish workflow in this repo.');
    }
    final environment = workflow.environment;
    return item(
      'pass',
      'Tag $tag will start ${workflow.file}'
          '${environment == null ? '' : ' in the environment "$environment"'}'
          '${run == null ? '' : ', and no release of it is running'}.',
      run,
    );
  }

  Future<CheckItem> _checkGitClean(
    String rootPath, {
    required bool allowDirty,
  }) async {
    final res = await processRunner.run(
      'git',
      const ['status', '--porcelain'],
      workingDirectory: rootPath,
      timeout: const Duration(seconds: 15),
    );
    if (res.exitCode == 127) {
      return const CheckItem(
        id: 'git_clean',
        title: 'Git working tree',
        status: 'warn',
        message: 'git executable not found on PATH.',
      );
    }
    if (!res.ok) {
      return CheckItem(
        id: 'git_clean',
        title: 'Git working tree',
        status: allowDirty ? 'warn' : 'fail',
        message: 'Not a git repository (or git status failed).',
      );
    }
    final dirtyLines =
        res.stdout
            .split('\n')
            .map((l) => l.trim())
            .where((l) => l.isNotEmpty)
            .toList();
    if (dirtyLines.isEmpty) {
      return const CheckItem(
        id: 'git_clean',
        title: 'Git working tree',
        status: 'pass',
        message: 'Working tree is clean.',
      );
    }
    return CheckItem(
      id: 'git_clean',
      title: 'Git working tree',
      status: allowDirty ? 'warn' : 'fail',
      message:
          '${dirtyLines.length} uncommitted change(s) in workspace'
          '${allowDirty ? ' (allowed via --allow-dirty).' : '. Commit or pass --allow-dirty.'}',
    );
  }

  CheckItem _checkPubspec(PackageInfo pkg) {
    final issues = <String>[];
    if (!pkg.isPublishable) {
      issues.add('Package has publish_to: none or no version.');
    }
    if (pkg.version == null || pkg.version!.isEmpty) {
      issues.add('Missing version in pubspec.yaml.');
    } else {
      try {
        Version.parse(pkg.version!);
      } on FormatException {
        issues.add('Invalid semver version "${pkg.version}".');
      }
    }
    if (!pkg.hasLicense) issues.add('Missing LICENSE file.');
    if (!pkg.hasReadme) issues.add('Missing README.md.');
    if ((pkg.description ?? '').trim().isEmpty) {
      issues.add('Missing description in pubspec.yaml.');
    }
    if (issues.isNotEmpty) {
      return CheckItem(
        id: 'pubspec_metadata',
        title: 'pubspec.yaml & core files',
        status: 'fail',
        message: issues.join(' '),
      );
    }
    final descLen = pkg.description!.length;
    if (descLen < 60 || descLen > 180) {
      return CheckItem(
        id: 'pubspec_metadata',
        title: 'pubspec.yaml & core files',
        status: 'warn',
        message:
            'Description length is $descLen chars (pub.dev recommends 60–180).',
      );
    }
    return const CheckItem(
      id: 'pubspec_metadata',
      title: 'pubspec.yaml & core files',
      status: 'pass',
      message: 'pubspec.yaml metadata, README, and LICENSE look healthy.',
    );
  }

  CheckItem _checkWorkspaceDeps(WorkspaceInfo ws, PackageInfo pkg) {
    final pkgIssues =
        ws.dependencyIssues.where((i) => i.packageName == pkg.name).toList();
    if (pkgIssues.isEmpty) {
      return const CheckItem(
        id: 'workspace_deps',
        title: 'Workspace dependencies',
        status: 'pass',
        message: 'No internal dependency issues or cycles.',
      );
    }
    final hasError = pkgIssues.any((i) => i.severity == 'error');
    return CheckItem(
      id: 'workspace_deps',
      title: 'Workspace dependencies',
      status: hasError ? 'fail' : 'warn',
      message: pkgIssues.map((i) => i.message).join(' | '),
    );
  }

  CheckItem _checkChangelog(PackageInfo pkg) {
    final file = File(p.join(pkg.path, 'CHANGELOG.md'));
    if (!file.existsSync()) {
      return const CheckItem(
        id: 'changelog',
        title: 'CHANGELOG entry',
        status: 'fail',
        message: 'Missing CHANGELOG.md.',
      );
    }
    final version = pkg.version;
    if (version == null || version.isEmpty) {
      return const CheckItem(
        id: 'changelog',
        title: 'CHANGELOG entry',
        status: 'fail',
        message: 'Cannot verify CHANGELOG.md without a package version.',
      );
    }
    final text = file.readAsStringSync();
    final heading = RegExp(
      r'^#{1,3}\s+\[?' + RegExp.escape(version) + r'\]?(\s|$|\()',
      multiLine: true,
    );
    final match = heading.firstMatch(text);
    if (match == null) {
      return CheckItem(
        id: 'changelog',
        title: 'CHANGELOG entry',
        status: 'fail',
        message: 'CHANGELOG.md has no heading for version $version.',
      );
    }
    // Ensure section body is non-empty before next version heading (`#`/`##`),
    // allowing Keep a Changelog `### Added` / `### Fixed` subsections inside.
    final rest = text.substring(match.end);
    final nextHeading = RegExp(r'^#{1,2}\s+', multiLine: true).firstMatch(rest);
    final sectionBody =
        (nextHeading == null ? rest : rest.substring(0, nextHeading.start))
            .trim();
    if (sectionBody.isEmpty) {
      return CheckItem(
        id: 'changelog',
        title: 'CHANGELOG entry',
        status: 'warn',
        message: 'CHANGELOG.md heading for $version has no release notes yet.',
      );
    }
    return CheckItem(
      id: 'changelog',
      title: 'CHANGELOG entry',
      status: 'pass',
      message: 'CHANGELOG.md contains release notes for $version.',
    );
  }

  Future<CheckItem> _checkFormat(PackageInfo pkg) async {
    final res = await processRunner.run(
      'dart',
      const ['format', '--output=none', '--set-exit-if-changed', '.'],
      workingDirectory: pkg.path,
      timeout: const Duration(minutes: 2),
    );
    if (res.ok) {
      return const CheckItem(
        id: 'format',
        title: 'Dart formatting',
        status: 'pass',
        message: 'All Dart files are properly formatted.',
      );
    }
    return CheckItem(
      id: 'format',
      title: 'Dart formatting',
      status: 'fail',
      message:
          'Unformatted files detected. Run `dart format .` in ${pkg.relativePath}.',
    );
  }

  Future<CheckItem> _checkAnalyze(PackageInfo pkg) async {
    final exe = pkg.isFlutter ? 'flutter' : 'dart';
    final res = await processRunner.run(
      exe,
      const ['analyze'],
      workingDirectory: pkg.path,
      timeout: const Duration(minutes: 3),
    );
    if (res.ok) {
      return CheckItem(
        id: 'analyze',
        title: 'Static analysis',
        status: 'pass',
        message: '`$exe analyze` passed with zero errors.',
      );
    }
    final firstLine = res.combinedOutput
        .split('\n')
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => 'exit ${res.exitCode}');
    return CheckItem(
      id: 'analyze',
      title: 'Static analysis',
      status: 'fail',
      message: '`$exe analyze` failed: $firstLine',
    );
  }

  Future<CheckItem> _checkTests(PackageInfo pkg) async {
    final testDir = Directory(p.join(pkg.path, 'test'));
    if (!testDir.existsSync()) {
      return const CheckItem(
        id: 'tests',
        title: 'Package tests',
        status: 'warn',
        message: 'No test/ directory found in package.',
      );
    }
    final exe = pkg.isFlutter ? 'flutter' : 'dart';
    final res = await processRunner.run(
      exe,
      const ['test'],
      workingDirectory: pkg.path,
      timeout: const Duration(minutes: 5),
    );
    if (res.ok) {
      return CheckItem(
        id: 'tests',
        title: 'Package tests',
        status: 'pass',
        message: '`$exe test` passed.',
      );
    }
    return CheckItem(
      id: 'tests',
      title: 'Package tests',
      status: 'fail',
      message: '`$exe test` failed (exit ${res.exitCode}).',
    );
  }

  static int? _compareSemver(String a, String b) {
    try {
      return Version.parse(a).compareTo(Version.parse(b));
    } on FormatException {
      return null;
    }
  }
}
