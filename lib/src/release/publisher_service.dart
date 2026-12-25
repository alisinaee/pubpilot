import '../auth/admin_links.dart';
import '../auth/auth_inspector.dart';
import '../checks/preflight_service.dart';
import '../core/config.dart';
import '../core/exceptions.dart';
import '../core/process_runner.dart';
import '../pub_api/models.dart';
import '../pub_api/pub_dev_client.dart';
import '../workspace/models.dart';
import 'release_planner.dart';

/// Outcome for a single package publish attempt.
class PackagePublishOutcome {
  const PackagePublishOutcome({
    required this.packageName,
    required this.version,
    required this.mode,
    required this.status,
    required this.message,
    this.gitTag,
    this.pubDevUrl,
    this.watchResult,
    this.adminUrl,
  });

  final String packageName;
  final String version;
  final String mode;

  /// `'published'`, `'tag_pushed'`, `'dry_run_ready'`, `'skipped'`, `'blocked'`.
  final String status;
  final String message;
  final String? gitTag;
  final String? pubDevUrl;
  final WatchResult? watchResult;
  final String? adminUrl;

  Map<String, Object?> toJson() => {
    'package': packageName,
    'version': version,
    'mode': mode,
    'status': status,
    'message': message,
    if (gitTag != null) 'gitTag': gitTag,
    if (pubDevUrl != null) 'pubDevUrl': pubDevUrl,
    if (adminUrl != null) 'adminUrl': adminUrl,
    if (watchResult != null) 'watch': watchResult!.toJson(),
  };
}

/// Aggregated publish result across one or more workspace packages.
class PublishReport {
  const PublishReport({
    required this.dryRun,
    required this.confirmed,
    required this.mode,
    required this.outcomes,
  });

  final bool dryRun;
  final bool confirmed;
  final String mode;
  final List<PackagePublishOutcome> outcomes;

  bool get allSucceeded => outcomes.every(
    (o) =>
        o.status == 'published' ||
        o.status == 'tag_pushed' ||
        o.status == 'dry_run_ready' ||
        o.status == 'skipped',
  );

  Map<String, Object?> toJson() => {
    'dryRun': dryRun,
    'confirmed': confirmed,
    'mode': mode,
    'allSucceeded': allSucceeded,
    'outcomes': outcomes.map((o) => o.toJson()).toList(),
  };
}

/// Options controlling gated release execution.
class PublishOptions {
  const PublishOptions({
    this.mode = 'auto',
    this.dryRun = false,
    this.confirm = false,
    this.watch = false,
    this.waitForScore = false,
    this.watchTimeout = const Duration(minutes: 5),
    this.remote = 'origin',
    this.preflightOptions = const PreflightOptions(),
  });

  /// `'auto'`, `'oidc'`, `'local'`, or `'service-account'`.
  final String mode;
  final bool dryRun;

  /// Explicit human approval gate required before mutating pub.dev or pushing tags.
  final bool confirm;
  final bool watch;
  final bool waitForScore;
  final Duration watchTimeout;
  final String remote;
  final PreflightOptions preflightOptions;
}

/// Hybrid gated publisher supporting:
/// 1. `oidc` — tag push triggering GitHub Actions OIDC (recommended for updates)
/// 2. `local` — `dart pub publish --force` via local `pub-credentials.json`
/// 3. `service-account` — headless CI publish via `PUB_TOKEN` / GCP credentials
class PublisherService {
  PublisherService({
    required this.preflightService,
    required this.pubDevClient,
    required this.authInspector,
    this.processRunner = const SystemProcessRunner(),
    this.adminLinksGenerator = const AdminLinksGenerator(),
  });

  final PreflightService preflightService;
  final PubDevClient pubDevClient;
  final AuthInspector authInspector;
  final ProcessRunner processRunner;
  final AdminLinksGenerator adminLinksGenerator;

  Future<PublishReport> publish({
    required WorkspaceInfo workspace,
    required List<PackageInfo> targets,
    PubpilotConfig? config,
    PublishOptions options = const PublishOptions(),
    Map<String, String>? env,
  }) async {
    if (targets.isEmpty) {
      throw const UsageException('No target packages selected for publishing.');
    }
    if (!const {
      'auto',
      'oidc',
      'local',
      'service-account',
    }.contains(options.mode)) {
      throw UsageException(
        'Invalid publish mode "${options.mode}". Use auto, oidc, local, or '
        'service-account.',
      );
    }

    final cfg = config ?? PubpilotConfig.load(workspace.rootPath, env: env);
    final auth = await authInspector.inspect(
      workspaceRoot: workspace.rootPath,
      env: env,
    );

    // 1. Mandatory preflight gate for every target package.
    final preflight = await preflightService.runWorkspace(
      workspace,
      targets: targets,
      config: cfg,
      options: options.preflightOptions,
    );

    if (!preflight.ready) {
      final failedNames = preflight.packages
          .where((p) => !p.ready)
          .map((p) => '${p.packageName}: ${p.blockers.join("; ")}')
          .join('\n');
      throw GateFailedException(
        'Pre-flight checks failed; publish aborted.\n$failedNames',
        details: preflight.toJson(),
      );
    }

    final preflightByName = {
      for (final r in preflight.packages) r.packageName: r,
    };

    // 2. Determine concrete mode per package & enforce pub.dev hard rules.
    final resolvedModes = <String, String>{};
    for (final pkg in targets) {
      final report = preflightByName[pkg.name]!;
      var mode = options.mode == 'auto' ? cfg.publishMode : options.mode;
      if (mode == 'auto') {
        if (report.isFirstPublish) {
          mode = 'local';
        } else if (auth.inGithubActions && auth.hasGithubOidcEndpoint) {
          mode =
              'service-account'; // Inside GHA runner, execute `dart pub publish --force` directly
        } else if (auth.oidcWorkflowFiles.isNotEmpty) {
          mode = 'oidc';
        } else if (auth.hasPubTokenEnv || auth.hasGcpCredentialsEnv) {
          mode = 'service-account';
        } else {
          mode = 'local';
        }
      }

      // First-publish hard rule on pub.dev: OIDC / GCP cannot create brand-new packages.
      if (report.isFirstPublish &&
          (mode == 'oidc' || mode == 'service-account')) {
        final links = adminLinksGenerator.generate(
          package: pkg,
          workspace: workspace,
          tagPatternOverride: cfg.tagPattern,
          githubEnvironment: cfg.githubEnvironment,
        );
        throw GateFailedException(
          'Package "${pkg.name}" has never been published to pub.dev. '
          'pub.dev requires version 1 to be published manually via a local '
          'Google login (`pubpilot publish ${pkg.name} --mode local --confirm`), '
          'after which you can enable OIDC at ${links.adminUrl}.',
          details: {'adminLinks': links.toJson()},
        );
      }

      resolvedModes[pkg.name] = mode;
    }

    // 3. Dry-run preview returns cleanly before touching pub.dev or git remote.
    if (options.dryRun) {
      return PublishReport(
        dryRun: true,
        confirmed: options.confirm,
        mode: options.mode,
        outcomes: [
          for (final pkg in targets)
            PackagePublishOutcome(
              packageName: pkg.name,
              version: pkg.version ?? '0.0.0',
              mode: resolvedModes[pkg.name]!,
              status: 'dry_run_ready',
              gitTag: ReleasePlanner.formatTag(
                workspace,
                pkg,
                tagPatternOverride: cfg.tagPattern,
              ),
              pubDevUrl:
                  '${cfg.pubHostedUrl}/packages/${pkg.name}/versions/${pkg.version}',
              message:
                  'All pre-flight checks passed. Pass --confirm (without '
                  '--dry-run) to execute ${resolvedModes[pkg.name]} publish.',
            ),
        ],
      );
    }

    // 4. Single explicit human confirmation gate.
    if (!options.confirm) {
      throw AuthOrConfirmationException(
        'Publishing to pub.dev is irreversible (versions cannot be deleted). '
        'All pre-flight checks passed — re-run with --confirm to proceed.',
        details: {
          'packages': [
            for (final pkg in targets)
              {
                'package': pkg.name,
                'version': pkg.version,
                'mode': resolvedModes[pkg.name],
                'tag': ReleasePlanner.formatTag(
                  workspace,
                  pkg,
                  tagPatternOverride: cfg.tagPattern,
                ),
              },
          ],
        },
      );
    }

    // 5. Execute wave-by-wave in topological order!
    final targetByName = {for (final pkg in targets) pkg.name: pkg};
    final orderedWaves = <List<PackageInfo>>[];
    for (final waveNames in workspace.publishWaves) {
      final wavePkgs = [
        for (final name in waveNames)
          if (targetByName[name] != null) targetByName[name]!,
      ];
      if (wavePkgs.isNotEmpty) orderedWaves.add(wavePkgs);
    }
    if (orderedWaves.isEmpty) {
      orderedWaves.add(targets);
    }

    final outcomes = <PackagePublishOutcome>[];
    // A shared pattern (no `{{name}}`) maps several packages to one tag.
    final pushedTags = <String>{};

    for (var w = 0; w < orderedWaves.length; w++) {
      final wave = orderedWaves[w];
      final hasMoreWaves = w < orderedWaves.length - 1;

      for (final pkg in wave) {
        final mode = resolvedModes[pkg.name]!;
        final ver = pkg.version ?? '0.0.0';
        final tag = ReleasePlanner.formatTag(
          workspace,
          pkg,
          tagPatternOverride: cfg.tagPattern,
        );
        final report = preflightByName[pkg.name]!;

        if (mode == 'oidc') {
          if (pushedTags.add(tag)) {
            final sharing = [
              for (final other in orderedWaves.expand((w) => w))
                if (resolvedModes[other.name] == 'oidc' &&
                    ReleasePlanner.formatTag(
                          workspace,
                          other,
                          tagPatternOverride: cfg.tagPattern,
                        ) ==
                        tag)
                  '${other.name} ${other.version ?? '0.0.0'}',
            ];
            await _createAndPushTag(
              workspace.rootPath,
              tag: tag,
              message: 'Release ${sharing.join(', ')}',
              remote: options.remote,
            );
          }
          WatchResult? watch;
          if (options.watch || hasMoreWaves) {
            watch = await pubDevClient.waitForVersion(
              pkg.name,
              ver,
              timeout: options.watchTimeout,
              waitForScore: options.waitForScore && !hasMoreWaves,
            );
          }
          outcomes.add(
            PackagePublishOutcome(
              packageName: pkg.name,
              version: ver,
              mode: mode,
              status: 'tag_pushed',
              gitTag: tag,
              pubDevUrl:
                  '${cfg.pubHostedUrl}/packages/${pkg.name}/versions/$ver',
              watchResult: watch,
              message:
                  'Pushed tag "$tag" to ${options.remote}; GitHub Actions OIDC '
                  'workflow will publish ${pkg.name} $ver.',
            ),
          );
        } else {
          // `local` or `service-account`
          if (mode == 'local' && !auth.localCredentials.isUsable) {
            throw AuthOrConfirmationException(
              'No usable local pub.dev credentials at '
              '${auth.localCredentials.path}. Run `dart pub login` once and '
              'retry.',
            );
          }
          if (mode == 'service-account' &&
              !auth.hasPubTokenEnv &&
              !auth.hasGcpCredentialsEnv &&
              !(auth.inGithubActions && auth.hasGithubOidcEndpoint) &&
              auth.configuredTokenRepos.isEmpty) {
            throw AuthOrConfirmationException(
              'Service-account publish mode requires PUB_TOKEN, '
              'GOOGLE_APPLICATION_CREDENTIALS, a configured `dart pub token`, '
              'or GitHub Actions OIDC runtime.',
            );
          }

          final exe = pkg.isFlutter ? 'flutter' : 'dart';
          final pubRes = await processRunner.run(
            exe,
            const ['pub', 'publish', '--force'],
            workingDirectory: pkg.path,
            timeout: const Duration(minutes: 5),
          );
          if (!pubRes.ok) {
            throw PubpilotException(
              'Failed to publish ${pkg.name} $ver (exit ${pubRes.exitCode}): '
              '${pubRes.combinedOutput}',
            );
          }

          WatchResult? watch;
          if (options.watch || hasMoreWaves) {
            watch = await pubDevClient.waitForVersion(
              pkg.name,
              ver,
              timeout: options.watchTimeout,
              waitForScore: options.waitForScore && !hasMoreWaves,
            );
          }

          final adminUrl =
              report.isFirstPublish
                  ? '${cfg.pubHostedUrl}/packages/${pkg.name}/admin'
                  : null;
          outcomes.add(
            PackagePublishOutcome(
              packageName: pkg.name,
              version: ver,
              mode: mode,
              status: 'published',
              pubDevUrl:
                  '${cfg.pubHostedUrl}/packages/${pkg.name}/versions/$ver',
              watchResult: watch,
              adminUrl: adminUrl,
              message:
                  report.isFirstPublish
                      ? 'Published ${pkg.name} $ver (first publish!). Next, '
                          'enable GitHub OIDC at $adminUrl.'
                      : 'Published ${pkg.name} $ver to ${cfg.pubHostedUrl}.',
            ),
          );
        }
      }
    }

    return PublishReport(
      dryRun: false,
      confirmed: true,
      mode: options.mode,
      outcomes: outcomes,
    );
  }

  Future<void> _createAndPushTag(
    String rootPath, {
    required String tag,
    required String message,
    required String remote,
  }) async {
    final tagRes = await processRunner.run(
      'git',
      ['tag', '-a', tag, '-m', message],
      workingDirectory: rootPath,
      timeout: const Duration(seconds: 30),
    );
    if (!tagRes.ok) {
      throw PubpilotException(
        'Failed to create git tag "$tag": ${tagRes.combinedOutput}',
      );
    }

    final pushRes = await processRunner.run(
      'git',
      ['push', remote, tag],
      workingDirectory: rootPath,
      timeout: const Duration(minutes: 2),
    );
    if (!pushRes.ok) {
      throw PubpilotException(
        'Created tag "$tag" locally, but failed to push to "$remote": '
        '${pushRes.combinedOutput}',
      );
    }
  }
}
