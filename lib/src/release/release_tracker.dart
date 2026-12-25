import 'dart:io';

import '../core/config.dart';
import '../core/exceptions.dart';
import '../core/exit_codes.dart';
import '../core/redactor.dart';
import '../github/github_client.dart';
import '../pub_api/models.dart';
import '../pub_api/pub_dev_client.dart';
import '../workspace/models.dart';
import '../workspace/workspace_resolver.dart';
import 'release_setup.dart';

/// State of the GitHub Actions run that a release tag started.
enum ReleaseRunState {
  /// The tag is not on GitHub.
  notStarted('not_started'),

  /// The tag is on GitHub, but it has no run yet.
  starting('starting'),
  running('running'),
  waitingForApproval('waiting_for_approval'),
  failed('failed'),

  /// A reviewer rejected the deployment.
  rejected('rejected'),
  cancelled('cancelled'),
  done('done'),

  /// GitHub could not be read.
  unknown('unknown');

  const ReleaseRunState(this.id);

  /// Stable name used in JSON output.
  final String id;

  /// A run that can still publish.
  bool get isActive =>
      this == starting || this == running || this == waitingForApproval;

  bool get isBroken => this == failed || this == rejected || this == cancelled;
}

/// The run a release tag started, in plain words.
class ReleaseRun {
  const ReleaseRun({
    required this.tag,
    required this.state,
    required this.message,
    this.workflow,
    this.runId,
    this.url,
    this.environments = const [],
    this.reviewers = const [],
    this.failedJobs = const [],
  });

  final String tag;
  final ReleaseRunState state;
  final String message;
  final String? workflow;
  final int? runId;
  final String? url;

  /// Environments waiting for a person.
  final List<String> environments;
  final List<String> reviewers;
  final List<String> failedJobs;

  /// What a person must do in the browser. pubpilot never approves.
  List<String> get approvalSteps => [
    if (state == ReleaseRunState.waitingForApproval) ...[
      'Open $url',
      'Click "Review deployments".',
      environments.isEmpty
          ? 'Tick the environment.'
          : 'Tick ${environments.map((e) => '"$e"').join(' and ')}.',
      'Click "Approve and deploy".',
    ],
  ];

  Map<String, Object?> toJson() => {
    'tag': tag,
    'state': state.id,
    'message': message,
    if (workflow != null) 'workflow': workflow,
    if (runId != null) 'runId': runId,
    if (url != null) 'url': url,
    if (state == ReleaseRunState.waitingForApproval)
      'approval': {
        'environments': environments,
        'reviewers': reviewers,
        'url': url,
        'steps': approvalSteps,
        'approvedBy': 'a person on GitHub, never pubpilot',
      },
    if (failedJobs.isNotEmpty) 'failedJobs': failedJobs,
  };
}

/// Whether one package of a release is live on pub.dev.
class ReleasedPackage {
  const ReleasedPackage({
    required this.name,
    required this.version,
    required this.live,
    required this.url,
    this.score,
    this.scoreReady = false,
    this.error,
  });

  final String name;
  final String version;
  final bool live;
  final String url;
  final PubScore? score;

  /// The score was computed for [version], not for an older one.
  final bool scoreReady;

  /// Set when pub.dev could not be read.
  final String? error;

  Map<String, Object?> toJson() => {
    'package': name,
    'version': version,
    'live': live,
    'url': url,
    if (score != null) 'score': score!.toJson(),
    'scoreReady': scoreReady,
    if (error != null) 'error': error,
  };
}

/// Everything one tag releases: its GitHub run and its packages.
class TagRelease {
  const TagRelease({required this.tag, required this.packages, this.run});

  final String tag;

  /// `null` when no publish workflow is known, so only pub.dev is followed.
  final ReleaseRun? run;
  final List<ReleasedPackage> packages;

  bool get allLive => packages.isNotEmpty && packages.every((p) => p.live);
  bool get allScored => packages.every((p) => p.scoreReady);
  int get liveCount => packages.where((p) => p.live).length;

  /// `'live'`, `'indexing'` (run done, pub.dev not ready yet), `'not_live'`
  /// (no run to follow), or the state of [run].
  String get state {
    if (allLive) return 'live';
    final run = this.run;
    if (run == null) return 'not_live';
    return run.state == ReleaseRunState.done ? 'indexing' : run.state.id;
  }

  String get message {
    final count = '$liveCount of ${packages.length} package(s) live on pub.dev';
    if (allLive) return 'All ${packages.length} package(s) are live.';
    final run = this.run;
    if (run == null) return '$count.';
    if (run.state.isBroken && liveCount > 0) {
      final missing = packages.where((p) => !p.live).map((p) => p.name);
      return '${run.message} $count; missing: ${missing.join(', ')}. Published '
          'versions are permanent, so a rerun must skip the live packages.';
    }
    return '${run.message} $count.';
  }

  /// Nothing more will happen without a person.
  bool isSettled({required bool waitForScore, required bool stopOnApproval}) {
    if (allLive) return !waitForScore || allScored;
    final state = run?.state;
    if (state == null) return false;
    return state.isBroken ||
        state == ReleaseRunState.notStarted ||
        stopOnApproval && state == ReleaseRunState.waitingForApproval;
  }

  Map<String, Object?> toJson() => {
    'tag': tag,
    'state': state,
    'message': message,
    'liveCount': liveCount,
    'packageCount': packages.length,
    if (run != null) 'run': run!.toJson(),
    'packages': packages.map((p) => p.toJson()).toList(),
  };
}

/// State of the whole workspace release.
class ReleaseReport {
  const ReleaseReport({
    required this.setup,
    required this.releases,
    this.waitForScore = false,
  });

  final ReleaseSetup setup;
  final List<TagRelease> releases;
  final bool waitForScore;

  bool get allLive => releases.every((r) => r.allLive);

  /// `0` live, `1` failed, `5` waiting for approval, `2` never started, `3`
  /// still not finished.
  int get exitCode {
    bool any(bool Function(ReleaseRunState) test) =>
        releases.any((r) => !r.allLive && r.run != null && test(r.run!.state));
    if (any((s) => s.isBroken)) return ExitCodes.error;
    if (any((s) => s == ReleaseRunState.waitingForApproval)) {
      return ExitCodes.authOrConfirmationRequired;
    }
    if (any((s) => s == ReleaseRunState.notStarted)) return ExitCodes.notFound;
    final finished =
        allLive && (!waitForScore || releases.every((r) => r.allScored));
    return finished ? ExitCodes.ok : ExitCodes.timeout;
  }

  Map<String, Object?> toJson() => {
    'allLive': allLive,
    'setup': setup.toJson(),
    'releases': releases.map((r) => r.toJson()).toList(),
  };
}

/// Follows a tag-triggered release on GitHub and pub.dev. Read-only.
class ReleaseTracker {
  ReleaseTracker({
    required this.github,
    required this.pubDevClient,
    Map<String, String>? env,
  }) : _env = env ?? Platform.environment;

  final GithubClient github;
  final PubDevClient pubDevClient;
  final Map<String, String> _env;

  // Without a login GitHub allows only 60 requests per hour.
  static const _anonymousInterval = Duration(minutes: 1);

  /// Finds the newest run that [tag] started. Never throws for GitHub errors:
  /// they become [ReleaseRunState.unknown]. Returns `null` when the workspace
  /// has no publish workflow to look for, or when the only run is this one.
  Future<ReleaseRun?> findRun(
    WorkspaceInfo workspace,
    ReleaseSetup setup,
    String tag,
  ) async {
    final slug = workspace.gitRemoteSlug;
    final files = {
      for (final w in setup.workflows)
        if (w.tagTriggers.isNotEmpty) w.file: w,
    };
    if (slug == null || files.isEmpty) return null;
    try {
      return await _findRun(slug, files, tag);
    } on GithubException catch (e) {
      return ReleaseRun(
        tag: tag,
        state: ReleaseRunState.unknown,
        message: 'The GitHub run could not be checked: ${e.message}',
        workflow: setup.workflowFor(tag)?.file,
      );
    }
  }

  Future<ReleaseRun?> _findRun(
    String slug,
    Map<String, PublishWorkflow> workflows,
    String tag,
  ) async {
    final listed = _map(
      await github.get(
        'repos/$slug/actions/runs',
        query: {'branch': tag, 'per_page': '50'},
      ),
    );
    if (listed == null) {
      throw GithubException(
        'GitHub repository $slug was not found, or you have no access to it.',
      );
    }
    final all =
        _maps(
            listed['workflow_runs'],
          ).where((r) => workflows.containsKey(_file(r))).toList()
          ..sort((a, b) => _int(b['id']).compareTo(_int(a['id'])));
    // `pubpilot publish` inside the release run must not block itself.
    final runs = [
      for (final r in all)
        if ('${r['id']}' != _env['GITHUB_RUN_ID']) r,
    ];
    if (runs.isEmpty && all.isNotEmpty) return null;

    if (runs.isEmpty) {
      final path = tag.split('/').map(Uri.encodeComponent).join('/');
      final ref = await github.get('repos/$slug/git/ref/tags/$path');
      return ref == null
          ? ReleaseRun(
            tag: tag,
            state: ReleaseRunState.notStarted,
            message: 'Tag $tag is not on GitHub, so no release has started.',
          )
          : ReleaseRun(
            tag: tag,
            state: ReleaseRunState.starting,
            message: 'Tag $tag is on GitHub, but it has no release run yet.',
          );
    }

    final run = runs.first;
    final id = _int(run['id']);
    final base = 'repos/$slug/actions/runs/$id';
    final file = _file(run);

    ReleaseRun result(
      ReleaseRunState state,
      String message, {
      List<String> environments = const [],
      List<String> reviewers = const [],
      List<String> failedJobs = const [],
    }) => ReleaseRun(
      tag: tag,
      state: state,
      message: message,
      workflow: file,
      runId: id,
      url: 'https://github.com/$slug/actions/runs/$id',
      environments: environments,
      reviewers: reviewers,
      failedJobs: failedJobs,
    );

    final status = '${run['status']}';
    if (status != 'completed') {
      final pending = _maps(await github.get('$base/pending_deployments'));
      final timed = <String>[];
      final gated = <String>[];
      final reviewers = <String>{};
      for (final item in pending) {
        final name = _text(_map(item['environment'])?['name']);
        final people = _maps(item['reviewers']);
        final onlyTimer = people.isEmpty && _int(item['wait_timer']) > 0;
        (onlyTimer ? timed : gated).add(name);
        for (final person in people) {
          final who = _map(person['reviewer']);
          reviewers.add(_text(who?['login'] ?? who?['name']));
        }
      }
      if (gated.isNotEmpty || status == 'waiting' && timed.isEmpty) {
        final known = workflows[file]?.environment;
        final names = gated.isEmpty && known != null ? [known] : gated;
        return result(
          ReleaseRunState.waitingForApproval,
          'The run waits for a person to approve it'
          '${names.isEmpty ? '' : ' in the environment ${names.map((n) => '"$n"').join(' and ')}'}.',
          environments: names,
          reviewers: reviewers.toList(),
        );
      }
      return result(ReleaseRunState.running, switch (status) {
        _ when timed.isNotEmpty =>
          'The run waits for the timer of the environment "${timed.first}".',
        'in_progress' => 'The run is working.',
        _ => 'The run is queued.',
      });
    }

    final conclusion = '${run['conclusion']}';
    if (conclusion == 'success') {
      return result(ReleaseRunState.done, 'The run finished.');
    }
    if (conclusion == 'cancelled') {
      return result(ReleaseRunState.cancelled, 'The run was cancelled.');
    }

    final failed = <String>[];
    final jobs = _map(await github.get('$base/jobs'));
    for (final job in _maps(jobs?['jobs'])) {
      if (!const {'failure', 'timed_out'}.contains(job['conclusion'])) continue;
      for (final step in _maps(job['steps'])) {
        if (const {'failure', 'timed_out'}.contains(step['conclusion'])) {
          failed.add('${_text(job['name'])} > ${_text(step['name'])}');
        }
      }
    }
    // A rejected job never runs a step. An older attempt may have been
    // rejected too, so a failed step wins.
    if (failed.isEmpty) {
      final reviews = _maps(await github.get('$base/approvals'));
      final rejected = {
        for (final r in reviews)
          if (r['state'] == 'rejected')
            for (final e in _maps(r['environments'])) _text(e['name']),
      };
      if (rejected.isNotEmpty) {
        return result(
          ReleaseRunState.rejected,
          'A reviewer rejected the run in the environment '
          '${rejected.map((n) => '"$n"').join(' and ')}.',
          environments: rejected.toList(),
        );
      }
    }
    return result(
      ReleaseRunState.failed,
      failed.isEmpty
          ? 'The run ended without publishing ($conclusion).'
          : 'The run failed at: ${failed.join(', ')}.',
      failedJobs: failed,
    );
  }

  /// Release state for an overview. Returns `null` when no workflow publishes
  /// this repository. With one tag per package, only tags whose package is not
  /// live yet are shown.
  Future<ReleaseReport?> status(
    WorkspaceInfo workspace,
    PubpilotConfig config,
  ) async {
    final setup = ReleaseSetup.detect(workspace, config);
    if (workspace.gitRemoteSlug == null ||
        !setup.workflows.any((w) => w.tagTriggers.isNotEmpty)) {
      return null;
    }
    var packages = workspace.publishablePackages;
    if (workspace.isMultiPackage && !setup.sharedTag) {
      final live = await Future.wait([
        for (final pkg in packages)
          _readPackage(
            pkg.name,
            pkg.version ?? '0.0.0',
            null,
            waitForScore: false,
          ),
      ]);
      packages = [
        for (final (i, pkg) in packages.indexed)
          if (!live[i].live) pkg,
      ];
    }
    return snapshot(workspace, setup, packages: packages);
  }

  /// Reads the state of the release once. [tag] picks an older release; by
  /// default the tags come from the local versions. Finished parts of
  /// [previous] are kept, and short failures do not erase what it knew.
  Future<ReleaseReport> snapshot(
    WorkspaceInfo workspace,
    ReleaseSetup setup, {
    String? tag,
    List<PackageInfo>? packages,
    bool waitForScore = false,
    bool refreshGithub = true,
    ReleaseReport? previous,
  }) async {
    final groups = _groups(workspace, setup, tag, packages);
    final before = {
      for (final r in previous?.releases ?? const <TagRelease>[]) r.tag: r,
    };
    final releases = await Future.wait([
      for (final entry in groups.entries)
        _snapshotTag(
          workspace,
          setup,
          entry.key,
          entry.value,
          waitForScore: waitForScore,
          refreshGithub: refreshGithub,
          previous: before[entry.key],
        ),
    ]);
    return ReleaseReport(
      setup: setup,
      releases: releases,
      waitForScore: waitForScore,
    );
  }

  Future<TagRelease> _snapshotTag(
    WorkspaceInfo workspace,
    ReleaseSetup setup,
    String tag,
    Map<String, String> versions, {
    required bool waitForScore,
    required bool refreshGithub,
    TagRelease? previous,
  }) async {
    // The run is read first: when it says "done", pub.dev is read after it.
    var run = previous?.run;
    final ended = run != null && !run.state.isActive && run.runId != null;
    if (previous == null || refreshGithub && !ended) {
      final fresh = await findRun(workspace, setup, tag);
      if (run == null || fresh?.state != ReleaseRunState.unknown) run = fresh;
    }
    final known = {
      for (final p in previous?.packages ?? const <ReleasedPackage>[])
        p.name: p,
    };
    final packages = await Future.wait([
      for (final e in versions.entries)
        _readPackage(e.key, e.value, known[e.key], waitForScore: waitForScore),
    ]);
    return TagRelease(tag: tag, run: run, packages: packages);
  }

  Future<ReleasedPackage> _readPackage(
    String name,
    String version,
    ReleasedPackage? known, {
    required bool waitForScore,
  }) async {
    if (known != null && known.live && (known.scoreReady || !waitForScore)) {
      return known;
    }
    final url = '${pubDevClient.baseUrl}/packages/$name/versions/$version';
    var live = known?.live ?? false;
    try {
      if (!live) {
        final info = await pubDevClient.getPackage(name, useCache: false);
        live = info?.hasVersion(version) ?? false;
      }
      final state =
          live ? await pubDevClient.getVersionScore(name, version) : null;
      return ReleasedPackage(
        name: name,
        version: version,
        live: live,
        url: url,
        score: state?.score,
        scoreReady: state?.ready ?? false,
      );
    } on PubpilotException catch (e) {
      return ReleasedPackage(
        name: name,
        version: version,
        live: live,
        url: url,
        error: Redactor.oneLine(e.message),
      );
    }
  }

  /// Polls until every package is live, the release needs a person, or
  /// [timeout] passes. Never throws for a slow or waiting release: read
  /// [ReleaseReport.exitCode] and the states instead.
  ///
  /// [tagJustPushed] treats a tag GitHub does not show yet as starting.
  Future<ReleaseReport> follow(
    WorkspaceInfo workspace,
    ReleaseSetup setup, {
    String? tag,
    List<PackageInfo>? packages,
    Duration timeout = const Duration(minutes: 5),
    Duration pollInterval = const Duration(seconds: 5),
    bool waitForScore = false,
    bool stopOnApproval = false,
    bool tagJustPushed = false,
    void Function(TagRelease)? onChange,
    Future<void> Function(Duration)? sleep,
  }) async {
    final sw = Stopwatch()..start();
    final delay = sleep ?? Future<void>.delayed;
    var slept = Duration.zero;
    var githubReadAt = Duration.zero;
    final shown = <String, String>{};
    ReleaseReport? report;

    while (true) {
      final now = sw.elapsed > slept ? sw.elapsed : slept;
      final refresh =
          !github.isAnonymous || now - githubReadAt >= _anonymousInterval;
      if (refresh) githubReadAt = now;
      report = await snapshot(
        workspace,
        setup,
        tag: tag,
        packages: packages,
        waitForScore: waitForScore,
        refreshGithub: refresh,
        previous: report,
      );
      for (final release in report.releases) {
        if (shown[release.tag] == release.message) continue;
        shown[release.tag] = release.message;
        onChange?.call(release);
      }

      final settled = report.releases.every(
        (r) =>
            r.isSettled(
              waitForScore: waitForScore,
              stopOnApproval: stopOnApproval,
            ) &&
            !(tagJustPushed && r.state == ReleaseRunState.notStarted.id),
      );
      final elapsed = sw.elapsed > slept ? sw.elapsed : slept;
      if (settled || elapsed >= timeout) return report;

      final remaining = timeout - elapsed;
      final pause = remaining < pollInterval ? remaining : pollInterval;
      await delay(pause);
      slept += pause;
    }
  }

  /// Explains why [version] of [packageName] is not live yet, when that is
  /// because its release run waits for a person or has ended badly.
  Future<PubpilotException?> explainMissingVersion(
    WorkspaceResolver resolver,
    String path,
    String packageName,
    String version,
  ) async {
    final WorkspaceInfo workspace;
    try {
      workspace = resolver.resolve(path);
    } on PubpilotException {
      return null; // Watching a package from outside its repository.
    }
    final config = PubpilotConfig.load(workspace.rootPath, env: _env);
    final pkg = workspace.findPublishable(packageName);
    if (pkg == null || pkg.version != version) return null;
    final setup = ReleaseSetup.detect(workspace, config);
    final run = await findRun(workspace, setup, setup.tagFor(workspace, pkg));
    if (run == null) return null;
    final details = {
      'package': packageName,
      'version': version,
      'run': run.toJson(),
    };
    if (run.state == ReleaseRunState.waitingForApproval) {
      return AuthOrConfirmationException(
        '$packageName $version is not live yet. ${run.message} '
        '${run.approvalSteps.join(' ')}',
        details: details,
      );
    }
    if (!run.state.isBroken) return null;
    return PubpilotException(
      '$packageName $version is not live. ${run.message} See ${run.url}',
      details: details,
    );
  }

  Map<String, Map<String, String>> _groups(
    WorkspaceInfo ws,
    ReleaseSetup setup,
    String? tag,
    List<PackageInfo>? only,
  ) {
    final groups = {
      for (final e in setup.packagesByTag(ws).entries)
        e.key: {
          for (final pkg in e.value)
            if (only == null || only.any((o) => o.name == pkg.name))
              pkg.name: pkg.version ?? '0.0.0',
        },
    }..removeWhere((_, packages) => packages.isEmpty);
    if (tag == null) return groups;
    if (groups[tag] case final current?) return {tag: current};

    // An older or newer tag: read the version out of its name.
    final matches = <String, String>{};
    for (final pkg in ws.publishablePackages) {
      final parts = setup.tagPattern
          .replaceAll('{{name}}', pkg.name)
          .split('{{version}}');
      if (parts.length != 2) continue;
      final version = RegExp(
        '^${RegExp.escape(parts[0])}(\\d+\\.\\d+\\.\\d+(?:[-+].+)?)'
        '${RegExp.escape(parts[1])}\$',
      ).firstMatch(tag)?.group(1);
      if (version != null) matches[pkg.name] = version;
    }
    if (matches.isEmpty) {
      throw UsageException(
        'Tag "$tag" does not fit the tag pattern "${setup.tagPattern}".',
      );
    }
    return {tag: matches};
  }

  static String _file(Map<String, Object?> run) =>
      '${run['path']}'.split('@').first;

  static Map<String, Object?>? _map(Object? value) =>
      value is Map<String, Object?> ? value : null;

  static List<Map<String, Object?>> _maps(Object? value) => [
    if (value is List)
      for (final item in value)
        if (item is Map<String, Object?>) item,
  ];

  static int _int(Object? value) => value is num ? value.toInt() : 0;

  static String _text(Object? value) => Redactor.oneLine('${value ?? '?'}');
}
