import 'dart:io';

import 'package:args/command_runner.dart' as args_runner;
import 'package:dart_mcp/stdio.dart';

import '../agents/agent_setup.dart';
import '../agents/skills.g.dart';
import '../auth/admin_links.dart';
import '../auth/auth_inspector.dart';
import '../auth/oidc_generator.dart';
import '../checks/doctor_service.dart';
import '../checks/outdated_service.dart';
import '../checks/preflight_service.dart';
import '../core/config.dart';
import '../core/disk_cache.dart';
import '../core/exceptions.dart';
import '../core/exit_codes.dart';
import '../core/process_runner.dart';
import '../core/redactor.dart';
import '../core/version.dart';
import '../github/github_client.dart';
import '../mcp/server.dart';
import '../mcp/tools.dart';
import '../pub_api/models.dart';
import '../pub_api/pub_dev_client.dart';
import '../release/publisher_service.dart';
import '../release/release_notes.dart';
import '../release/release_planner.dart';
import '../release/release_setup.dart';
import '../release/release_tracker.dart';
import '../release/version_bumper.dart';
import '../workspace/workspace_resolver.dart';
import 'agent_guide.dart';
import 'io.dart';
import 'render.dart';
import 'schema.dart';

/// Shared execution context passed to every CLI command.
class PubpilotCliContext {
  PubpilotCliContext({
    required this.io,
    required this.processRunner,
    required this.pubDevClient,
    required this.workspaceResolver,
    required this.env,
    required this.defaultPath,
    required this.jsonOutput,
    required this.noCache,
    required this.releaseTracker,
  });

  final CliIo io;
  final ProcessRunner processRunner;
  final PubDevClient pubDevClient;
  final WorkspaceResolver workspaceResolver;
  final Map<String, String> env;
  final String defaultPath;
  final bool jsonOutput;
  final bool noCache;
  final ReleaseTracker releaseTracker;
}

/// Top-level CLI runner for `pubpilot`.
class PubpilotCli {
  PubpilotCli({
    CliIo? io,
    ProcessRunner? processRunner,
    PubDevClient? pubDevClient,
    GithubClient? githubClient,
    WorkspaceResolver? workspaceResolver,
    Map<String, String>? env,
  }) : _io = io ?? CliIo(),
       _processRunner = processRunner ?? const SystemProcessRunner(),
       _customPubDevClient = pubDevClient,
       _customGithubClient = githubClient,
       _workspaceResolver = workspaceResolver ?? const WorkspaceResolver(),
       _env = env ?? Platform.environment;

  final CliIo _io;
  final ProcessRunner _processRunner;
  final PubDevClient? _customPubDevClient;
  final GithubClient? _customGithubClient;
  final WorkspaceResolver _workspaceResolver;
  final Map<String, String> _env;

  Future<int> run(List<String> args) async {
    final runner = _buildRunner();
    PubDevClient? ownedClient;
    try {
      final top = runner.parse(args);
      if (top.flag('version')) {
        if (top.flag('json')) {
          _io.writeln(
            CliRenderer.json({'name': 'pubpilot', 'version': pubpilotVersion}),
          );
        } else {
          _io.writeln('pubpilot $pubpilotVersion');
        }
        return ExitCodes.ok;
      }

      if (top.command == null && !top.flag('help')) {
        _io.writeln(runner.usage);
        return ExitCodes.ok;
      }

      final noCache = top.flag('no-cache');
      final rootPath = top.option('path') ?? Directory.current.path;
      final cfg = PubpilotConfig.load(rootPath, env: _env);
      final client =
          _customPubDevClient ??
          (ownedClient = PubDevClient(
            cache: DiskCache(enabled: !noCache),
            baseUrl: cfg.pubHostedUrl,
          ));

      _activeContext = PubpilotCliContext(
        io: _io,
        processRunner: _processRunner,
        pubDevClient: client,
        workspaceResolver: _workspaceResolver,
        env: _env,
        defaultPath: rootPath,
        jsonOutput: top.flag('json'),
        noCache: noCache,
        releaseTracker: ReleaseTracker(
          github:
              _customGithubClient ??
              GithubClient(processRunner: _processRunner, env: _env),
          pubDevClient: client,
          env: _env,
        ),
      );

      final result = await runner.runCommand(top);
      return result ?? ExitCodes.ok;
    } on args_runner.UsageException catch (e) {
      if (args.contains('--json')) {
        _io.writeln(
          CliRenderer.json({'error': e.message, 'exitCode': ExitCodes.usage}),
        );
      } else {
        _io.writeErr('${e.message}\n\n${e.usage}');
      }
      return ExitCodes.usage;
    } on PubpilotException catch (e) {
      if (args.contains('--json')) {
        _io.writeln(CliRenderer.json(e.toJson()));
      } else {
        _io.writeErr('Error: ${e.message}');
      }
      return e.exitCode;
    } on FormatException catch (e) {
      if (args.contains('--json')) {
        _io.writeln(
          CliRenderer.json({'error': e.message, 'exitCode': ExitCodes.usage}),
        );
      } else {
        _io.writeErr('Usage error: ${e.message}');
      }
      return ExitCodes.usage;
    } catch (e) {
      final safe = Redactor.redact('$e');
      if (args.contains('--json')) {
        _io.writeln(
          CliRenderer.json({'error': safe, 'exitCode': ExitCodes.error}),
        );
      } else {
        _io.writeErr('Unexpected error: $safe');
      }
      return ExitCodes.error;
    } finally {
      ownedClient?.close();
    }
  }

  late PubpilotCliContext _activeContext;

  args_runner.CommandRunner<int> _buildRunner() {
    final runner =
        args_runner.CommandRunner<int>(
            'pubpilot',
            'Pub.dev maintainer & publisher CLI and MCP server for humans and AI agents.',
          )
          ..argParser.addOption(
            'path',
            abbr: 'p',
            help:
                'Workspace or package root directory (default: current directory).',
          )
          ..argParser.addFlag(
            'json',
            negatable: false,
            help: 'Print structured JSON output to stdout.',
          )
          ..argParser.addFlag(
            'no-cache',
            negatable: false,
            help: 'Bypass the local pub.dev disk cache.',
          )
          ..argParser.addFlag(
            'version',
            abbr: 'V',
            negatable: false,
            help: 'Print the pubpilot version.',
          );

    runner
      ..addCommand(_DoctorCommand(() => _activeContext))
      ..addCommand(_StatusCommand(() => _activeContext))
      ..addCommand(_HealthCommand(() => _activeContext))
      ..addCommand(_SearchCommand(() => _activeContext))
      ..addCommand(_AuthCommand(() => _activeContext))
      ..addCommand(_OidcCommand(() => _activeContext))
      ..addCommand(_PreflightCommand(() => _activeContext))
      ..addCommand(_OutdatedCommand(() => _activeContext))
      ..addCommand(_NotesCommand(() => _activeContext))
      ..addCommand(_BumpCommand(() => _activeContext))
      ..addCommand(_PlanCommand(() => _activeContext))
      ..addCommand(_PublishCommand(() => _activeContext))
      ..addCommand(_WatchCommand(() => _activeContext))
      ..addCommand(_McpCommand(() => _activeContext))
      ..addCommand(_SetupAgentsCommand(() => _activeContext))
      ..addCommand(_SkillsCommand(() => _activeContext))
      ..addCommand(_AgentGuideCommand(() => _activeContext))
      ..addCommand(_SchemaCommand(() => _activeContext));
    return runner;
  }
}

abstract class _PubpilotCommand extends args_runner.Command<int> {
  _PubpilotCommand(this._getCtx, {bool addCommonFlags = true}) {
    if (addCommonFlags) {
      argParser
        ..addOption(
          'path',
          abbr: 'p',
          help: 'Workspace or package root directory.',
        )
        ..addFlag(
          'json',
          negatable: false,
          help: 'Print structured JSON output to stdout.',
        )
        ..addFlag(
          'no-cache',
          negatable: false,
          help: 'Bypass the local pub.dev disk cache.',
        );
    }
  }
  final PubpilotCliContext Function() _getCtx;
  PubpilotCliContext get ctx => _getCtx();

  bool get isJson =>
      ctx.jsonOutput ||
      (argResults?.options.contains('json') == true &&
          argResults!.flag('json'));

  bool get isNoCache =>
      ctx.noCache ||
      (argResults?.options.contains('no-cache') == true &&
          argResults!.flag('no-cache'));

  String get targetPath {
    if (argResults?.options.contains('path') == true) {
      final local = argResults!.option('path');
      if (local != null && local.trim().isNotEmpty) return local.trim();
    }
    return ctx.defaultPath;
  }
}

class _DoctorCommand extends _PubpilotCommand {
  _DoctorCommand(super.getCtx);

  @override
  String get name => 'doctor';

  @override
  String get description =>
      'Check Dart/Flutter SDK, git, pana, auth status, and workspace health.';

  @override
  Future<int> run() async {
    final service = DoctorService(
      processRunner: ctx.processRunner,
      workspaceResolver: ctx.workspaceResolver,
    );
    final report = await service.run(targetPath, env: ctx.env);
    ctx.io.writeln(
      isJson ? CliRenderer.json(report.toJson()) : CliRenderer.doctor(report),
    );
    return report.ok ? ExitCodes.ok : ExitCodes.gateFailed;
  }
}

class _StatusCommand extends _PubpilotCommand {
  _StatusCommand(super.getCtx) {
    argParser.addFlag(
      'offline',
      negatable: false,
      help: 'Skip live pub.dev version lookups.',
    );
  }

  @override
  String get name => 'status';

  @override
  String get description =>
      'Show workspace packages, publish waves, live pub.dev drift, and the '
      'GitHub release run.';

  @override
  Future<int> run() async {
    final offline = argResults!.flag('offline');
    final ws = ctx.workspaceResolver.resolve(targetPath);
    final live = <String, PackageHealthReport>{};

    if (!offline) {
      final pairs = await Future.wait(
        ws.publishablePackages.map((pkg) async {
          try {
            final h = await ctx.pubDevClient.getHealth(
              pkg.name,
              useCache: !isNoCache,
            );
            return MapEntry(pkg.name, h);
          } on Exception {
            return null;
          }
        }),
      );
      for (final entry in pairs) {
        if (entry != null) live[entry.key] = entry.value;
      }
    }
    final release =
        offline
            ? null
            : await ctx.releaseTracker.status(
              ws,
              PubpilotConfig.load(ws.rootPath, env: ctx.env),
            );

    if (isJson) {
      ctx.io.writeln(
        CliRenderer.json({
          'workspace': ws.toJson(),
          if (!offline)
            'livePubDev': {
              for (final entry in live.entries) entry.key: entry.value.toJson(),
            },
          if (release != null) 'release': release.toJson(),
        }),
      );
    } else {
      ctx.io.writeln(CliRenderer.status(ws, live, release: release));
    }
    return ws.hasCycle ? ExitCodes.gateFailed : ExitCodes.ok;
  }
}

class _HealthCommand extends _PubpilotCommand {
  _HealthCommand(super.getCtx) {
    argParser.addFlag(
      'all',
      negatable: false,
      help: 'Check live pub.dev health for all publishable workspace packages.',
    );
  }

  @override
  String get name => 'health';

  @override
  String get description =>
      'Inspect live pub.dev score, downloads, publisher, and security advisories.';

  @override
  Future<int> run() async {
    final rest = argResults!.rest;
    final all = argResults!.flag('all');
    final names = <String>[];

    if (rest.isNotEmpty) {
      names.addAll(rest);
    } else if (all) {
      final ws = ctx.workspaceResolver.resolve(targetPath);
      names.addAll(ws.publishablePackages.map((p) => p.name));
    } else {
      final ws = ctx.workspaceResolver.resolve(targetPath);
      names.addAll(ws.publishablePackages.map((p) => p.name));
    }

    final reports = await Future.wait(
      names.map((n) => ctx.pubDevClient.getHealth(n, useCache: !isNoCache)),
    );
    if (isJson) {
      ctx.io.writeln(
        CliRenderer.json({
          'count': reports.length,
          'packages': reports.map((r) => r.toJson()).toList(),
        }),
      );
    } else {
      ctx.io.writeln(CliRenderer.health(reports));
    }
    return ExitCodes.ok;
  }
}

class _SearchCommand extends _PubpilotCommand {
  _SearchCommand(super.getCtx) {
    argParser.addOption(
      'limit',
      abbr: 'l',
      defaultsTo: '10',
      help: 'Maximum packages to return (1-25).',
    );
  }

  @override
  String get name => 'search';

  @override
  String get description =>
      'Search pub.dev packages with scores and latest versions.';

  @override
  Future<int> run() async {
    if (argResults!.rest.isEmpty) {
      throw const UsageException('Usage: pubpilot search <query>');
    }
    final query = argResults!.rest.join(' ');
    final limit = (int.tryParse(argResults!.option('limit') ?? '10') ?? 10)
        .clamp(1, 25);
    final items = await ctx.pubDevClient.search(
      query,
      limit: limit,
      useCache: !isNoCache,
    );
    if (isJson) {
      ctx.io.writeln(
        CliRenderer.json({
          'query': query,
          'count': items.length,
          'results': items.map((i) => i.toJson()).toList(),
        }),
      );
    } else {
      ctx.io.writeln(CliRenderer.search(query, items));
    }
    return ExitCodes.ok;
  }
}

class _AuthCommand extends _PubpilotCommand {
  _AuthCommand(super.getCtx) : super(addCommonFlags: false) {
    addSubcommand(_AuthStatusSubcommand(_getCtx));
    addSubcommand(_AuthAdminLinksSubcommand(_getCtx));
  }

  @override
  String get name => 'auth';

  @override
  String get description =>
      'Inspect pub.dev auth state and generate admin deep-links.';
}

class _AuthStatusSubcommand extends _PubpilotCommand {
  _AuthStatusSubcommand(super.getCtx);

  @override
  String get name => 'status';

  @override
  String get description =>
      'Inspect local pub-credentials.json metadata (no secrets), CI env, and OIDC workflows.';

  @override
  Future<int> run() async {
    final inspector = AuthInspector(processRunner: ctx.processRunner);
    final report = await inspector.inspect(
      workspaceRoot: targetPath,
      env: ctx.env,
    );
    ctx.io.writeln(
      isJson
          ? CliRenderer.json(report.toJson())
          : CliRenderer.authStatus(report),
    );
    return ExitCodes.ok;
  }
}

class _AuthAdminLinksSubcommand extends _PubpilotCommand {
  _AuthAdminLinksSubcommand(super.getCtx) {
    argParser
      ..addOption(
        'environment',
        help: 'Optional GitHub Actions deployment environment.',
      )
      ..addOption('tag-pattern', help: 'Override suggested tag pattern.')
      ..addOption(
        'retract-version',
        help: 'Version to highlight in retract instructions.',
      )
      ..addOption(
        'replaced-by',
        help: 'Replacement package name when discontinuing.',
      );
  }

  @override
  String get name => 'admin-links';

  @override
  String get description =>
      'Generate exact pub.dev Web Admin deep-links for OIDC, retract, discontinue, and uploaders.';

  @override
  Future<int> run() async {
    final ws = ctx.workspaceResolver.resolve(targetPath);
    final pkgArg = argResults!.rest.isNotEmpty ? argResults!.rest.first : null;
    final targets = ctx.workspaceResolver.selectPackages(
      ws,
      packageName: pkgArg,
    );
    final config = PubpilotConfig.load(ws.rootPath, env: ctx.env);
    final setup = ReleaseSetup.detect(ws, config);
    final gen = AdminLinksGenerator(baseUrl: config.pubHostedUrl);
    final bundles = [
      for (final pkg in targets)
        gen.generate(
          package: pkg,
          workspace: ws,
          tagPatternOverride:
              argResults!.option('tag-pattern') ?? setup.tagPattern,
          githubEnvironment:
              argResults!.option('environment') ??
              config.githubEnvironment ??
              setup.environment,
          versionToRetract: argResults!.option('retract-version'),
          replacedBy: argResults!.option('replaced-by'),
        ),
    ];
    ctx.io.writeln(
      isJson
          ? CliRenderer.json({
            'packages': bundles.map((b) => b.toJson()).toList(),
          })
          : CliRenderer.adminLinks(bundles),
    );
    return ExitCodes.ok;
  }
}

class _OidcCommand extends _PubpilotCommand {
  _OidcCommand(super.getCtx) : super(addCommonFlags: false) {
    addSubcommand(_OidcInitSubcommand(_getCtx));
  }

  @override
  String get name => 'oidc';

  @override
  String get description =>
      'Manage zero-secret GitHub Actions OIDC publishing workflows.';
}

class _OidcInitSubcommand extends _PubpilotCommand {
  _OidcInitSubcommand(super.getCtx) {
    argParser
      ..addFlag(
        'write',
        negatable: false,
        help: 'Write the workflow file to disk.',
      )
      ..addFlag(
        'force',
        negatable: false,
        help: 'Overwrite an existing workflow file.',
      )
      ..addOption(
        'environment',
        help: 'Optional GitHub Actions environment name.',
      )
      ..addOption(
        'file',
        defaultsTo: 'publish.yml',
        help: 'Workflow filename.',
      );
  }

  @override
  String get name => 'init';

  @override
  String get description =>
      'Preview or generate .github/workflows/publish.yml for pub.dev OIDC.';

  @override
  Future<int> run() async {
    final ws = ctx.workspaceResolver.resolve(targetPath);
    final config = PubpilotConfig.load(ws.rootPath, env: ctx.env);
    final setup = ReleaseSetup.detect(ws, config);
    final res = const OidcWorkflowGenerator().generate(
      ws,
      workflowFileName: argResults!.option('file') ?? 'publish.yml',
      tagPattern: setup.tagPattern,
      githubEnvironment:
          argResults!.option('environment') ??
          config.githubEnvironment ??
          setup.environment,
      otherWorkflows: [for (final w in setup.workflows) w.file],
      write: argResults!.flag('write'),
      force: argResults!.flag('force'),
    );
    ctx.io.writeln(
      isJson ? CliRenderer.json(res.toJson()) : CliRenderer.oidcWorkflow(res),
    );
    return ExitCodes.ok;
  }
}

class _PreflightCommand extends _PubpilotCommand {
  _PreflightCommand(super.getCtx) {
    argParser
      ..addFlag(
        'allow-dirty',
        negatable: false,
        help: 'Do not fail on uncommitted git changes.',
      )
      ..addFlag(
        'skip-tests',
        negatable: false,
        help: 'Skip running package tests.',
      )
      ..addFlag(
        'skip-dry-run',
        negatable: false,
        help: 'Skip `pub publish --dry-run`.',
      )
      ..addFlag(
        'skip-live-check',
        negatable: false,
        help: 'Skip live pub.dev version check.',
      )
      ..addFlag(
        'skip-score',
        negatable: false,
        help: 'Skip pana / static score check.',
      )
      ..addFlag(
        'require-pana',
        negatable: false,
        help: 'Fail if pana is not installed.',
      )
      ..addOption('min-score', help: 'Minimum required pub.dev score (0-160).');
  }

  @override
  String get name => 'preflight';

  @override
  String get description =>
      'Run full pre-publish gate suite across one or all workspace packages.';

  @override
  Future<int> run() async {
    final ws = ctx.workspaceResolver.resolve(targetPath);
    final pkgArg = argResults!.rest.isNotEmpty ? argResults!.rest.first : null;
    final targets = ctx.workspaceResolver.selectPackages(
      ws,
      packageName: pkgArg,
    );
    final minScoreRaw = argResults!.option('min-score');
    final minScore = minScoreRaw != null ? int.tryParse(minScoreRaw) : null;
    if (minScoreRaw != null && minScore == null) {
      throw UsageException(
        'Invalid --min-score "$minScoreRaw". Expected an integer.',
      );
    }

    final service = PreflightService(
      pubDevClient: ctx.pubDevClient,
      processRunner: ctx.processRunner,
      releaseTracker: ctx.releaseTracker,
    );
    final report = await service.runWorkspace(
      ws,
      targets: targets,
      config: PubpilotConfig.load(ws.rootPath, env: ctx.env),
      options: PreflightOptions(
        allowDirty: argResults!.flag('allow-dirty'),
        skipTests: argResults!.flag('skip-tests'),
        skipDryRun: argResults!.flag('skip-dry-run'),
        skipLiveCheck: argResults!.flag('skip-live-check'),
        skipScore: argResults!.flag('skip-score'),
        requirePana: argResults!.flag('require-pana'),
        minScore: minScore,
      ),
    );
    ctx.io.writeln(
      isJson
          ? CliRenderer.json(report.toJson())
          : CliRenderer.preflight(report),
    );
    return report.ready ? ExitCodes.ok : ExitCodes.gateFailed;
  }
}

class _BumpCommand extends _PubpilotCommand {
  _BumpCommand(super.getCtx) {
    argParser
      ..addFlag(
        'apply',
        negatable: false,
        help: 'Write version and changelog updates to disk.',
      )
      ..addOption('note', help: 'Changelog bullet note for the new version.')
      ..addFlag(
        'from-git',
        negatable: false,
        help:
            'Draft changelog bullets from Conventional Commits since last tag.',
      )
      ..addFlag(
        'no-changelog',
        negatable: false,
        help: 'Skip updating CHANGELOG.md.',
      )
      ..addFlag(
        'no-sync-deps',
        negatable: false,
        help: 'Skip syncing sibling dependency ranges.',
      )
      ..addOption(
        'pre-id',
        defaultsTo: 'dev',
        help: 'Prerelease label when bumping with `pre`.',
      );
  }

  @override
  String get name => 'bump';

  @override
  String get description =>
      'Preview or apply lossless pubspec.yaml version bumps and CHANGELOG updates.';

  @override
  Future<int> run() async {
    if (argResults!.rest.isEmpty) {
      throw const UsageException(
        'Usage: pubpilot bump <patch|minor|major|pre|x.y.z> [package] [--apply]',
      );
    }
    final spec = argResults!.rest.first;
    final pkgArg = argResults!.rest.length > 1 ? argResults!.rest[1] : null;
    final ws = ctx.workspaceResolver.resolve(targetPath);
    final targets = ctx.workspaceResolver.selectPackages(
      ws,
      packageName: pkgArg,
    );

    var note = argResults!.option('note');
    if ((note == null || note.trim().isEmpty) && argResults!.flag('from-git')) {
      final drafted = await ReleaseNotesGenerator(
        processRunner: ctx.processRunner,
      ).generate(
        workspace: ws,
        package: targets.length == 1 ? targets.first : null,
        version: 'next',
      );
      final lines =
          drafted.markdown
              .split('\n')
              .where((l) => l.startsWith('- '))
              .toList();
      if (lines.isNotEmpty) note = lines.join('\n');
    }

    final res = const VersionBumper().bump(
      workspace: ws,
      targets: targets,
      spec: spec,
      apply: argResults!.flag('apply'),
      syncInternalDeps: !argResults!.flag('no-sync-deps'),
      updateChangelog: !argResults!.flag('no-changelog'),
      changelogNote: note,
      preId: argResults!.option('pre-id') ?? 'dev',
    );
    ctx.io.writeln(
      isJson ? CliRenderer.json(res.toJson()) : CliRenderer.bump(res),
    );
    return ExitCodes.ok;
  }
}

class _OutdatedCommand extends _PubpilotCommand {
  _OutdatedCommand(super.getCtx) {
    argParser
      ..addFlag(
        'direct-only',
        negatable: false,
        help: 'Show only direct and dev dependencies.',
      )
      ..addFlag(
        'no-transitive',
        negatable: false,
        help: 'Hide transitive dependencies.',
      );
  }

  @override
  String get name => 'outdated';

  @override
  String get description =>
      'Audit outdated, discontinued, retracted, or advisory-affected dependencies.';

  @override
  Future<int> run() async {
    final ws = ctx.workspaceResolver.resolve(targetPath);
    final pkgArg = argResults!.rest.isNotEmpty ? argResults!.rest.first : null;
    final pkg =
        pkgArg != null
            ? ctx.workspaceResolver.selectSinglePackage(ws, packageName: pkgArg)
            : null;
    final report = await OutdatedService(
      processRunner: ctx.processRunner,
    ).check(
      workspace: ws,
      package: pkg,
      directOnly: argResults!.flag('direct-only'),
      includeTransitive: !argResults!.flag('no-transitive'),
    );
    ctx.io.writeln(
      isJson ? CliRenderer.json(report.toJson()) : CliRenderer.outdated(report),
    );
    return report.riskCount > 0 ? ExitCodes.gateFailed : ExitCodes.ok;
  }
}

class _NotesCommand extends _PubpilotCommand {
  _NotesCommand(super.getCtx) {
    argParser
      ..addOption('since', help: 'Base git ref/tag (default: latest git tag).')
      ..addOption('version', help: 'Version heading for drafted release notes.')
      ..addOption(
        'format',
        defaultsTo: 'markdown',
        allowed: const ['markdown', 'github'],
        help: 'Output format: markdown (Keep a Changelog) or github.',
      )
      ..addFlag(
        'date',
        negatable: false,
        help: 'Append ISO date (YYYY-MM-DD) to heading.',
      )
      ..addFlag(
        'include-internal',
        negatable: false,
        help: 'Include chore/ci/style/test/build commits.',
      );
  }

  @override
  String get name => 'notes';

  @override
  String get description =>
      'Draft categorized Keep a Changelog / GitHub release notes from git commits.';

  @override
  Future<int> run() async {
    final ws = ctx.workspaceResolver.resolve(targetPath);
    final pkgArg = argResults!.rest.isNotEmpty ? argResults!.rest.first : null;
    final pkg =
        pkgArg != null
            ? ctx.workspaceResolver.selectSinglePackage(ws, packageName: pkgArg)
            : null;
    final res = await ReleaseNotesGenerator(
      processRunner: ctx.processRunner,
    ).generate(
      workspace: ws,
      package: pkg,
      version: argResults!.option('version'),
      sinceRef: argResults!.option('since'),
      includeDate: argResults!.flag('date'),
      includeInternal: argResults!.flag('include-internal'),
      format: argResults!.option('format') ?? 'markdown',
    );
    ctx.io.writeln(
      isJson ? CliRenderer.json(res.toJson()) : CliRenderer.releaseNotes(res),
    );
    return ExitCodes.ok;
  }
}

class _PlanCommand extends _PubpilotCommand {
  _PlanCommand(super.getCtx) {
    argParser.addFlag(
      'offline',
      negatable: false,
      help: 'Skip live pub.dev version checks.',
    );
  }

  @override
  String get name => 'plan';

  @override
  String get description =>
      'Build wave-ordered workspace release plan with git tags and modes.';

  @override
  Future<int> run() async {
    final ws = ctx.workspaceResolver.resolve(targetPath);
    final pkgArg = argResults!.rest.isNotEmpty ? argResults!.rest.first : null;
    final targets =
        pkgArg != null
            ? ctx.workspaceResolver.selectPackages(ws, packageName: pkgArg)
            : null;
    final planner = ReleasePlanner(
      pubDevClient: ctx.pubDevClient,
      authInspector: AuthInspector(processRunner: ctx.processRunner),
      releaseTracker: ctx.releaseTracker,
    );
    final plan = await planner.build(
      ws,
      targets: targets,
      config: PubpilotConfig.load(ws.rootPath, env: ctx.env),
      skipLiveLookup: argResults!.flag('offline'),
    );
    ctx.io.writeln(
      isJson ? CliRenderer.json(plan.toJson()) : CliRenderer.plan(plan),
    );
    return plan.hasCycle ? ExitCodes.gateFailed : ExitCodes.ok;
  }
}

class _PublishCommand extends _PubpilotCommand {
  _PublishCommand(super.getCtx) {
    argParser
      ..addOption(
        'mode',
        defaultsTo: 'auto',
        allowed: const ['auto', 'oidc', 'local', 'service-account'],
        help: 'Publishing mode.',
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Validate and preview without uploading or pushing tags.',
      )
      ..addFlag(
        'confirm',
        negatable: false,
        help: 'Explicit approval required for irreversible publish.',
      )
      ..addFlag(
        'watch',
        negatable: false,
        help: 'Wait until published version appears live on pub.dev.',
      )
      ..addFlag(
        'wait-score',
        negatable: false,
        help: 'Wait until pub.dev score updates (with --watch).',
      )
      ..addFlag(
        'stop-on-approval',
        negatable: false,
        help: 'With --watch, return (exit 5) when the run waits for approval.',
      )
      ..addOption(
        'timeout',
        defaultsTo: '300',
        help: 'Watch timeout in seconds.',
      )
      ..addOption(
        'remote',
        defaultsTo: 'origin',
        help: 'Git remote for OIDC tag push.',
      )
      ..addFlag(
        'allow-dirty',
        negatable: false,
        help: 'Allow uncommitted changes during preflight.',
      )
      ..addFlag(
        'skip-tests',
        negatable: false,
        help: 'Skip package tests during preflight.',
      )
      ..addOption('min-score', help: 'Minimum required pub.dev score (0-160).');
  }

  @override
  String get name => 'publish';

  @override
  String get description =>
      'Run mandatory preflight and execute gated pub.dev publish.';

  @override
  Future<int> run() async {
    final ws = ctx.workspaceResolver.resolve(targetPath);
    final pkgArg = argResults!.rest.isNotEmpty ? argResults!.rest.first : null;
    final targets = ctx.workspaceResolver.selectPackages(
      ws,
      packageName: pkgArg,
    );
    final minScoreRaw = argResults!.option('min-score');
    final minScore = minScoreRaw != null ? int.tryParse(minScoreRaw) : null;
    final timeoutSec = (int.tryParse(argResults!.option('timeout') ?? '300') ??
            300)
        .clamp(10, 1800);

    final preflight = PreflightService(
      pubDevClient: ctx.pubDevClient,
      processRunner: ctx.processRunner,
      releaseTracker: ctx.releaseTracker,
    );
    final publisher = PublisherService(
      preflightService: preflight,
      pubDevClient: ctx.pubDevClient,
      authInspector: AuthInspector(processRunner: ctx.processRunner),
      processRunner: ctx.processRunner,
      releaseTracker: ctx.releaseTracker,
    );
    final report = await publisher.publish(
      workspace: ws,
      targets: targets,
      config: PubpilotConfig.load(ws.rootPath, env: ctx.env),
      env: ctx.env,
      options: PublishOptions(
        mode: argResults!.option('mode') ?? 'auto',
        dryRun: argResults!.flag('dry-run'),
        confirm: argResults!.flag('confirm'),
        watch: argResults!.flag('watch'),
        waitForScore: argResults!.flag('wait-score'),
        watchTimeout: Duration(seconds: timeoutSec),
        stopOnApproval: argResults!.flag('stop-on-approval'),
        onChange: (r) => ctx.io.writeErr(CliRenderer.releaseProgress(r)),
        remote: argResults!.option('remote') ?? 'origin',
        preflightOptions: PreflightOptions(
          allowDirty: argResults!.flag('allow-dirty'),
          skipTests: argResults!.flag('skip-tests'),
          minScore: minScore,
        ),
      ),
    );
    ctx.io.writeln(
      isJson ? CliRenderer.json(report.toJson()) : CliRenderer.publish(report),
    );
    return report.exitCode;
  }
}

class _WatchCommand extends _PubpilotCommand {
  _WatchCommand(super.getCtx) {
    argParser
      ..addFlag(
        'wait-score',
        negatable: false,
        help: 'Also wait until pub.dev score updates.',
      )
      ..addOption(
        'tag',
        help: 'Follow this release tag instead of the local versions.',
      )
      ..addFlag(
        'stop-on-approval',
        negatable: false,
        help: 'Return (exit 5) as soon as the run waits for approval.',
      )
      ..addOption('timeout', defaultsTo: '300', help: 'Timeout in seconds.')
      ..addOption(
        'interval',
        defaultsTo: '5',
        help: 'Poll interval in seconds.',
      );
  }

  @override
  String get name => 'watch';

  @override
  String get description =>
      'Follow the workspace release (GitHub run and pub.dev), or poll one '
      'package version until it is live.';

  @override
  Future<int> run() async {
    final rest = argResults!.rest;
    final tag = argResults!.option('tag');
    if (rest.length == 1 || rest.length > 2 || rest.isNotEmpty && tag != null) {
      throw const UsageException(
        'Usage: pubpilot watch [--tag <tag>] | pubpilot watch <package> <version>',
      );
    }
    final timeout = Duration(
      seconds: (int.tryParse(argResults!.option('timeout') ?? '300') ?? 300)
          .clamp(5, rest.isEmpty ? 86400 : 1800),
    );
    final interval = Duration(
      seconds: (int.tryParse(argResults!.option('interval') ?? '5') ?? 5).clamp(
        2,
        60,
      ),
    );
    final waitForScore = argResults!.flag('wait-score');

    if (rest.isEmpty) {
      final ws = ctx.workspaceResolver.resolve(targetPath);
      final config = PubpilotConfig.load(ws.rootPath, env: ctx.env);
      final report = await ctx.releaseTracker.follow(
        ws,
        ReleaseSetup.detect(ws, config),
        tag: tag,
        timeout: timeout,
        pollInterval: interval,
        waitForScore: waitForScore,
        stopOnApproval: argResults!.flag('stop-on-approval'),
        onChange: (r) => ctx.io.writeErr(CliRenderer.releaseProgress(r)),
      );
      ctx.io.writeln(
        isJson
            ? CliRenderer.json(report.toJson())
            : CliRenderer.release(report),
      );
      return report.exitCode;
    }

    final WatchResult res;
    try {
      res = await ctx.pubDevClient.waitForVersion(
        rest[0],
        rest[1],
        timeout: timeout,
        pollInterval: interval,
        waitForScore: waitForScore,
      );
    } on PubpilotTimeoutException catch (e) {
      if (e.details?['found'] == true) rethrow;
      throw await ctx.releaseTracker.explainMissingVersion(
            ctx.workspaceResolver,
            targetPath,
            rest[0],
            rest[1],
          ) ??
          e;
    }
    ctx.io.writeln(
      isJson ? CliRenderer.json(res.toJson()) : CliRenderer.watch(res),
    );
    return ExitCodes.ok;
  }
}

class _McpCommand extends _PubpilotCommand {
  _McpCommand(super.getCtx) {
    argParser.addFlag(
      'allow-publish',
      negatable: false,
      help:
          'Allow confirmed publish_package mutations over MCP '
          '(or env PUBPILOT_ALLOW_PUBLISH=true).',
    );
  }

  @override
  String get name => 'mcp';

  @override
  String get description => 'Start the pubpilot MCP server over stdio.';

  @override
  Future<int> run() async {
    final allowPublish =
        argResults!.flag('allow-publish') ||
        ctx.env['PUBPILOT_ALLOW_PUBLISH']?.toLowerCase() == 'true';
    final tools = PubpilotMcpTools(
      releaseTracker: ctx.releaseTracker,
      defaultPath: targetPath,
      pubDevClient: ctx.pubDevClient,
      processRunner: ctx.processRunner,
      workspaceResolver: ctx.workspaceResolver,
      allowPublish: allowPublish,
    );
    final server = PubpilotMcpServer(
      stdioChannel(input: stdin, output: stdout),
      tools,
      allowPublish: allowPublish,
    );
    stderr.writeln(
      'pubpilot mcp $pubpilotVersion serving over stdio '
      '(publish mutations: ${allowPublish ? 'gated-on' : 'dry-run-only'})',
    );
    await server.done;
    return ExitCodes.ok;
  }
}

class _SetupAgentsCommand extends _PubpilotCommand {
  _SetupAgentsCommand(super.getCtx) {
    argParser
      ..addFlag(
        'all',
        negatable: false,
        help: 'Configure all 9 supported AI agents.',
      )
      ..addOption(
        'scope',
        defaultsTo: 'project',
        allowed: const ['project', 'global'],
        help:
            'Install configs & skills in project directory or user global directory.',
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Preview planned changes without writing.',
      )
      ..addFlag(
        'force',
        negatable: false,
        help: 'Overwrite differing existing pubpilot entries/skills.',
      )
      ..addFlag(
        'allow-publish',
        negatable: false,
        help: 'Pass --allow-publish in generated MCP server args.',
      )
      ..addFlag(
        'no-skills',
        negatable: false,
        help: 'Skip installing SKILL.md files.',
      )
      ..addFlag(
        'no-mcp',
        negatable: false,
        help: 'Skip writing MCP config files.',
      );
  }

  @override
  String get name => 'setup-agents';

  @override
  String get description =>
      'Install pubpilot MCP server config and universal Agent Skills across AI coding agents.';

  @override
  Future<int> run() async {
    final all = argResults!.flag('all');
    final rest = argResults!.rest;
    if (!all && rest.isEmpty) {
      final supported = AgentSetupService.allTargets
          .map((t) => t.name)
          .join(', ');
      throw UsageException(
        'Specify agent target(s) or pass --all. Supported: $supported',
      );
    }
    final targets = AgentSetupService.parseTargets(all ? const ['all'] : rest);
    final res = const AgentSetupService().setup(
      projectRoot: targetPath,
      targets: targets,
      scope: argResults!.option('scope') ?? 'project',
      dryRun: argResults!.flag('dry-run'),
      force: argResults!.flag('force'),
      allowPublish: argResults!.flag('allow-publish'),
      installSkills: !argResults!.flag('no-skills'),
      installMcp: !argResults!.flag('no-mcp'),
    );
    ctx.io.writeln(
      isJson ? CliRenderer.json(res.toJson()) : CliRenderer.setupAgents(res),
    );
    return res.hasRefusals ? ExitCodes.gateFailed : ExitCodes.ok;
  }
}

class _SkillsCommand extends _PubpilotCommand {
  _SkillsCommand(super.getCtx);

  @override
  String get name => 'skills';

  @override
  String get description =>
      'List, inspect, or export embedded universal Agent Skills.';

  @override
  Future<int> run() async {
    final rest = argResults!.rest;
    final sub = rest.isEmpty ? 'list' : rest.first.toLowerCase();

    switch (sub) {
      case 'list':
        final names = embeddedSkills.keys.toList()..sort();
        if (isJson) {
          ctx.io.writeln(CliRenderer.json({'skills': names}));
        } else {
          for (final n in names) {
            ctx.io.writeln(n);
          }
        }
        return ExitCodes.ok;
      case 'show':
        if (rest.length < 2) {
          throw const UsageException(
            'Usage: pubpilot skills show <skill-name>',
          );
        }
        final name = rest[1];
        final content = embeddedSkills[name];
        if (content == null) {
          throw NotFoundException(
            'Skill "$name" not found. Available: ${embeddedSkills.keys.join(', ')}',
          );
        }
        if (isJson) {
          ctx.io.writeln(CliRenderer.json({'name': name, 'content': content}));
        } else {
          ctx.io.writeln(content.trimRight());
        }
        return ExitCodes.ok;
      case 'export':
        if (rest.length < 2) {
          throw const UsageException(
            'Usage: pubpilot skills export <output-dir>',
          );
        }
        final written = const AgentSetupService().exportSkills(rest[1]);
        if (isJson) {
          ctx.io.writeln(CliRenderer.json({'exported': written}));
        } else {
          for (final f in written) {
            ctx.io.writeln('Exported $f');
          }
        }
        return ExitCodes.ok;
      default:
        throw UsageException(
          'Unknown skills action "$sub". Use list, show <name>, or export <dir>.',
        );
    }
  }
}

class _AgentGuideCommand extends _PubpilotCommand {
  _AgentGuideCommand(super.getCtx);

  @override
  String get name => 'agent-guide';

  @override
  String get description => 'Print compact workflow cheat sheet for AI agents.';

  @override
  Future<int> run() async {
    if (isJson) {
      ctx.io.writeln(CliRenderer.json({'guide': pubpilotAgentGuide}));
    } else {
      ctx.io.writeln(pubpilotAgentGuide.trimRight());
    }
    return ExitCodes.ok;
  }
}

class _SchemaCommand extends _PubpilotCommand {
  _SchemaCommand(super.getCtx);

  @override
  String get name => 'schema';

  @override
  String get description =>
      'Print machine-readable CLI schema (commands, options, exit codes).';

  @override
  Future<int> run() async {
    ctx.io.writeln(CliRenderer.json(buildCliSchema()));
    return ExitCodes.ok;
  }
}
