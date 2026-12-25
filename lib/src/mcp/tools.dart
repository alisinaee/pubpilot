import 'dart:convert';

import '../auth/admin_links.dart';
import '../auth/auth_inspector.dart';
import '../auth/oidc_generator.dart';
import '../checks/doctor_service.dart';
import '../checks/outdated_service.dart';
import '../checks/preflight_service.dart';
import '../core/config.dart';
import '../core/exceptions.dart';
import '../core/process_runner.dart';
import '../core/redactor.dart';
import '../github/github_client.dart';
import '../pub_api/pub_dev_client.dart';
import '../release/publisher_service.dart';
import '../release/release_notes.dart';
import '../release/release_planner.dart';
import '../release/release_setup.dart';
import '../release/release_tracker.dart';
import '../release/version_bumper.dart';
import '../workspace/workspace_resolver.dart';

/// Shared application service facade invoked by the MCP server.
class PubpilotMcpTools {
  PubpilotMcpTools({
    required this.defaultPath,
    required this.pubDevClient,
    this.processRunner = const SystemProcessRunner(),
    this.workspaceResolver = const WorkspaceResolver(),
    this.versionBumper = const VersionBumper(),
    this.oidcGenerator = const OidcWorkflowGenerator(),
    this.adminLinksGenerator = const AdminLinksGenerator(),
    this.allowPublish = false,
    ReleaseTracker? releaseTracker,
  }) : releaseTracker =
           releaseTracker ??
           ReleaseTracker(
             github: GithubClient(processRunner: processRunner),
             pubDevClient: pubDevClient,
           ),
       authInspector = AuthInspector(processRunner: processRunner),
       doctorService = DoctorService(
         processRunner: processRunner,
         workspaceResolver: workspaceResolver,
       ) {
    preflightService = PreflightService(
      pubDevClient: pubDevClient,
      processRunner: processRunner,
      releaseTracker: this.releaseTracker,
    );
    releasePlanner = ReleasePlanner(
      pubDevClient: pubDevClient,
      authInspector: authInspector,
      releaseTracker: this.releaseTracker,
    );
    publisherService = PublisherService(
      preflightService: preflightService,
      pubDevClient: pubDevClient,
      authInspector: authInspector,
      processRunner: processRunner,
      adminLinksGenerator: adminLinksGenerator,
      releaseTracker: this.releaseTracker,
    );
  }

  final String defaultPath;
  final PubDevClient pubDevClient;
  final ProcessRunner processRunner;
  final WorkspaceResolver workspaceResolver;
  final AuthInspector authInspector;
  final DoctorService doctorService;
  final ReleaseTracker releaseTracker;
  late final PreflightService preflightService;
  final VersionBumper versionBumper;
  final OidcWorkflowGenerator oidcGenerator;
  final AdminLinksGenerator adminLinksGenerator;
  late final ReleasePlanner releasePlanner;
  late final PublisherService publisherService;
  final bool allowPublish;

  String _path(Map<String, Object?> args) {
    final p = _optStr(args, 'path');
    return (p != null && p.isNotEmpty) ? p : defaultPath;
  }

  static String? _optStr(Map<String, Object?> args, String key) {
    final v = args[key];
    if (v == null) return null;
    if (v is! String) throw UsageException('"$key" must be a string.');
    final trimmed = v.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static String _reqStr(Map<String, Object?> args, String key) {
    final v = _optStr(args, key);
    if (v == null) throw UsageException('"$key" is required.');
    return v;
  }

  static bool _bool(
    Map<String, Object?> args,
    String key, {
    bool fallback = false,
  }) {
    final v = args[key];
    if (v == null) return fallback;
    if (v is bool) return v;
    throw UsageException('"$key" must be a boolean.');
  }

  static int? _optInt(Map<String, Object?> args, String key) {
    final v = args[key];
    if (v == null) return null;
    if (v is num) return v.toInt();
    throw UsageException('"$key" must be an integer.');
  }

  static String _pretty(Object? data) =>
      const JsonEncoder.withIndent('  ').convert(data);

  Future<String> doctor(Map<String, Object?> args) async {
    final report = await doctorService.run(_path(args));
    return _pretty(report.toJson());
  }

  Future<String> workspaceStatus(Map<String, Object?> args) async {
    final root = _path(args);
    final offline = _bool(args, 'offline');
    final useCache = !_bool(args, 'no_cache');
    final ws = workspaceResolver.resolve(root);

    final liveMap = <String, Object?>{};
    if (!offline) {
      final reports = await Future.wait(
        ws.publishablePackages.map((pkg) async {
          try {
            final health = await pubDevClient.getHealth(
              pkg.name,
              useCache: useCache,
            );
            return MapEntry(pkg.name, health.toJson());
          } on Exception catch (e) {
            return MapEntry(pkg.name, {'error': Redactor.redact('$e')});
          }
        }),
      );
      for (final entry in reports) {
        liveMap[entry.key] = entry.value;
      }
    }

    final release =
        offline
            ? null
            : await releaseTracker.status(ws, PubpilotConfig.load(ws.rootPath));
    final payload = {
      'workspace': ws.toJson(),
      if (!offline) 'livePubDev': liveMap,
      if (release != null) 'release': release.toJson(),
    };
    return offline
        ? _pretty(payload)
        : Redactor.wrapUntrustedData(_pretty(payload));
  }

  Future<String> authStatus(Map<String, Object?> args) async {
    final report = await authInspector.inspect(workspaceRoot: _path(args));
    return _pretty(report.toJson());
  }

  Future<String> adminLinks(Map<String, Object?> args) async {
    final root = _path(args);
    final ws = workspaceResolver.resolve(root);
    final targets = workspaceResolver.selectPackages(
      ws,
      packageName: _optStr(args, 'package'),
    );
    final config = PubpilotConfig.load(ws.rootPath);
    final setup = ReleaseSetup.detect(ws, config);
    final env =
        _optStr(args, 'environment') ??
        config.githubEnvironment ??
        setup.environment;
    final tagPattern = _optStr(args, 'tag_pattern') ?? setup.tagPattern;
    final retract = _optStr(args, 'retract_version');
    final replacedBy = _optStr(args, 'replaced_by');

    final bundles = [
      for (final pkg in targets)
        adminLinksGenerator
            .generate(
              package: pkg,
              workspace: ws,
              tagPatternOverride: tagPattern,
              githubEnvironment: env,
              versionToRetract: retract,
              replacedBy: replacedBy,
            )
            .toJson(),
    ];
    return _pretty({'packages': bundles});
  }

  Future<String> packageHealth(Map<String, Object?> args) async {
    final pkgArg = _optStr(args, 'package');
    final useCache = !_bool(args, 'no_cache');
    final names = <String>[];

    if (pkgArg != null) {
      names.add(pkgArg);
    } else {
      final ws = workspaceResolver.resolve(_path(args));
      for (final pkg in ws.publishablePackages) {
        names.add(pkg.name);
      }
    }

    final reports = await Future.wait(
      names.map((n) => pubDevClient.getHealth(n, useCache: useCache)),
    );
    final json = _pretty({
      'count': reports.length,
      'packages': reports.map((r) => r.toJson()).toList(),
    });
    return Redactor.wrapUntrustedData(json);
  }

  Future<String> pubSearch(Map<String, Object?> args) async {
    final query = _reqStr(args, 'query');
    final limit = (_optInt(args, 'limit') ?? 10).clamp(1, 25);
    final useCache = !_bool(args, 'no_cache');
    final items = await pubDevClient.search(
      query,
      limit: limit,
      useCache: useCache,
    );
    final json = _pretty({
      'query': query,
      'count': items.length,
      'results': items.map((i) => i.toJson()).toList(),
    });
    return Redactor.wrapUntrustedData(json);
  }

  Future<String> oidcWorkflow(Map<String, Object?> args) async {
    final ws = workspaceResolver.resolve(_path(args));
    final config = PubpilotConfig.load(ws.rootPath);
    final setup = ReleaseSetup.detect(ws, config);
    final res = oidcGenerator.generate(
      ws,
      workflowFileName: _optStr(args, 'file') ?? 'publish.yml',
      tagPattern: setup.tagPattern,
      githubEnvironment:
          _optStr(args, 'environment') ??
          config.githubEnvironment ??
          setup.environment,
      otherWorkflows: [for (final w in setup.workflows) w.file],
      write: _bool(args, 'write'),
      force: _bool(args, 'force'),
    );
    return _pretty(res.toJson());
  }

  Future<String> preflightCheck(Map<String, Object?> args) async {
    final root = _path(args);
    final ws = workspaceResolver.resolve(root);
    final targets = workspaceResolver.selectPackages(
      ws,
      packageName: _optStr(args, 'package'),
    );
    final report = await preflightService.runWorkspace(
      ws,
      targets: targets,
      options: PreflightOptions(
        allowDirty: _bool(args, 'allow_dirty'),
        skipTests: _bool(args, 'skip_tests'),
        skipDryRun: _bool(args, 'skip_dry_run'),
        skipLiveCheck: _bool(args, 'skip_live_check'),
        skipScore: _bool(args, 'skip_score'),
        requirePana: _bool(args, 'require_pana'),
        minScore: _optInt(args, 'min_score'),
      ),
    );
    return _pretty(report.toJson());
  }

  Future<String> checkOutdated(Map<String, Object?> args) async {
    final ws = workspaceResolver.resolve(_path(args));
    final pkgArg = _optStr(args, 'package');
    final pkg =
        pkgArg != null
            ? workspaceResolver.selectSinglePackage(ws, packageName: pkgArg)
            : null;
    final report = await OutdatedService(processRunner: processRunner).check(
      workspace: ws,
      package: pkg,
      directOnly: _bool(args, 'direct_only'),
      includeTransitive: !_bool(args, 'no_transitive'),
    );
    return Redactor.wrapUntrustedData(_pretty(report.toJson()));
  }

  Future<String> draftReleaseNotes(Map<String, Object?> args) async {
    final ws = workspaceResolver.resolve(_path(args));
    final pkgArg = _optStr(args, 'package');
    final pkg =
        pkgArg != null
            ? workspaceResolver.selectSinglePackage(ws, packageName: pkgArg)
            : null;
    final res = await ReleaseNotesGenerator(
      processRunner: processRunner,
    ).generate(
      workspace: ws,
      package: pkg,
      version: _optStr(args, 'version'),
      sinceRef: _optStr(args, 'since'),
      includeDate: _bool(args, 'include_date'),
      includeInternal: _bool(args, 'include_internal'),
      format: _optStr(args, 'format') ?? 'markdown',
    );
    return _pretty(res.toJson());
  }

  Future<String> bumpVersion(Map<String, Object?> args) async {
    final root = _path(args);
    final spec = _reqStr(args, 'spec');
    final dryRun = _bool(args, 'dry_run', fallback: true);
    final ws = workspaceResolver.resolve(root);
    final targets = workspaceResolver.selectPackages(
      ws,
      packageName: _optStr(args, 'package'),
    );
    final result = versionBumper.bump(
      workspace: ws,
      targets: targets,
      spec: spec,
      apply: !dryRun,
      syncInternalDeps: !_bool(args, 'no_sync_deps'),
      updateChangelog: !_bool(args, 'no_changelog'),
      changelogNote: _optStr(args, 'note'),
      preId: _optStr(args, 'pre_id') ?? 'dev',
    );
    return _pretty(result.toJson());
  }

  Future<String> releasePlan(Map<String, Object?> args) async {
    final root = _path(args);
    final ws = workspaceResolver.resolve(root);
    final pkgArg = _optStr(args, 'package');
    final targets =
        pkgArg != null
            ? workspaceResolver.selectPackages(ws, packageName: pkgArg)
            : null;
    final plan = await releasePlanner.build(
      ws,
      targets: targets,
      skipLiveLookup: _bool(args, 'offline'),
    );
    return _pretty(plan.toJson());
  }

  Future<String> watchVersion(Map<String, Object?> args) async {
    final pkg = _optStr(args, 'package');
    final version = _optStr(args, 'version');
    final tag = _optStr(args, 'tag');
    if ((pkg == null) != (version == null) || pkg != null && tag != null) {
      throw const UsageException(
        'Pass "package" and "version" together to watch one package, or leave '
        'both out (optionally with "tag") to follow the workspace release.',
      );
    }
    final timeout = Duration(
      seconds: (_optInt(args, 'timeout_seconds') ?? 180).clamp(5, 600),
    );
    final interval = Duration(
      seconds: (_optInt(args, 'interval_seconds') ?? 5).clamp(2, 60),
    );
    final waitForScore = _bool(args, 'wait_for_score');

    if (pkg == null || version == null) {
      final ws = workspaceResolver.resolve(_path(args));
      final report = await releaseTracker.follow(
        ws,
        ReleaseSetup.detect(ws, PubpilotConfig.load(ws.rootPath)),
        tag: tag,
        timeout: timeout,
        pollInterval: interval,
        waitForScore: waitForScore,
        stopOnApproval: _bool(args, 'stop_on_approval', fallback: true),
      );
      return _pretty(report.toJson());
    }

    try {
      final res = await pubDevClient.waitForVersion(
        pkg,
        version,
        timeout: timeout,
        pollInterval: interval,
        waitForScore: waitForScore,
      );
      return _pretty(res.toJson());
    } on PubpilotTimeoutException catch (e) {
      if (e.details?['found'] == true) rethrow;
      throw await releaseTracker.explainMissingVersion(
            workspaceResolver,
            _path(args),
            pkg,
            version,
          ) ??
          e;
    }
  }

  Future<String> publishPackage(Map<String, Object?> args) async {
    final root = _path(args);
    final dryRun = _bool(args, 'dry_run');
    final confirm = _bool(args, 'confirm');

    if (!allowPublish && !dryRun) {
      throw const AuthOrConfirmationException(
        'MCP server is running in read-only/preview mode (publish mutations '
        'disabled). Start the server with `pubpilot mcp --allow-publish` (or '
        'PUBPILOT_ALLOW_PUBLISH=true) AND pass confirm: true, or run '
        '`pubpilot publish --confirm` from the terminal.',
      );
    }

    final ws = workspaceResolver.resolve(root);
    final targets = workspaceResolver.selectPackages(
      ws,
      packageName: _optStr(args, 'package'),
    );
    final cfg = PubpilotConfig.load(ws.rootPath);
    final report = await publisherService.publish(
      workspace: ws,
      targets: targets,
      config: cfg,
      options: PublishOptions(
        mode: _optStr(args, 'mode') ?? 'auto',
        dryRun: dryRun,
        confirm: confirm,
        watch: _bool(args, 'watch'),
        waitForScore: _bool(args, 'wait_for_score'),
        stopOnApproval: _bool(args, 'stop_on_approval', fallback: true),
        watchTimeout: Duration(
          seconds: (_optInt(args, 'timeout_seconds') ?? 300).clamp(10, 900),
        ),
        remote: _optStr(args, 'remote') ?? 'origin',
        preflightOptions: PreflightOptions(
          allowDirty: _bool(args, 'allow_dirty'),
          skipTests: _bool(args, 'skip_tests'),
          minScore: _optInt(args, 'min_score'),
        ),
      ),
    );
    return _pretty(report.toJson());
  }
}
