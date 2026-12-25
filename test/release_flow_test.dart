import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:pubpilot/pubpilot.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

/// A hand-written release workflow: one tag, a protected environment, and a
/// loop that publishes the packages in order.
const _workflow = r'''
name: Release
on:
  push:
    tags:
      - 'v[0-9]+.[0-9]+.[0-9]+*'
permissions:
  contents: read
  id-token: write
jobs:
  publish:
    runs-on: ubuntu-latest
    environment: pub.dev
    steps:
      - uses: actions/checkout@v4
      - name: Tag matches
        run: grep '^version:' packages/app_ext/pubspec.yaml
      - name: Publish core first, then add-ons
        run: |
          for pkg in core app_ext; do
            (cd packages/$pkg && dart pub publish --force)
          done
''';

const _runId = 77;
const _runUrl = 'https://github.com/example/sample/actions/runs/$_runId';

/// Fake GitHub and pub.dev behind HTTP.
class _World {
  _World(this.root);

  final Directory root;
  final requests = <http.BaseRequest>[];

  bool tagExists = true;
  Map<String, Object?>? run;
  List<Object?> pending = [];
  List<Object?> approvals = [];
  List<Object?> jobs = [];
  final live = <String>{};
  final scored = <String>{};

  /// Set to make one host fail: `'github'` or `'pub'`.
  final failing = <String>{};
  int githubStatus = 200;

  void setRun(String status, [String? conclusion]) =>
      run = {
        'id': _runId,
        'path': '.github/workflows/release.yml',
        'head_branch': 'v1.1.0',
        'status': status,
        'conclusion': conclusion,
      };

  void waitForApproval() {
    setRun('waiting');
    pending = [
      {
        'environment': {'id': 1, 'name': 'pub.dev'},
        'wait_timer': 0,
        'current_user_can_approve': true,
        'reviewers': [
          {
            'type': 'User',
            'reviewer': {'login': 'octocat'},
          },
        ],
      },
    ];
  }

  Future<http.Response> _answer(http.Request req) async {
    requests.add(req);
    final path = req.url.path;
    http.Response json(Object? body, [int status = 200]) =>
        http.Response(jsonEncode(body), status);

    if (req.url.host == 'api.github.com') {
      if (failing.contains('github')) throw http.ClientException('no network');
      if (githubStatus != 200) return json({'message': 'x'}, githubStatus);
      if (path.endsWith('/actions/runs')) {
        return json({
          'workflow_runs': [
            // Another workflow on the same tag must be ignored.
            {'id': 99, 'path': '.github/workflows/ci.yml', 'status': 'queued'},
            if (run != null && req.url.queryParameters['branch'] == 'v1.1.0')
              run,
          ],
        });
      }
      if (path.endsWith('/pending_deployments')) return json(pending);
      if (path.endsWith('/approvals')) return json(approvals);
      if (path.endsWith('/jobs')) return json({'jobs': jobs});
      if (path.endsWith('/git/ref/tags/v1.1.0') && tagExists) return json({});
      return json({'message': 'Not Found'}, 404);
    }

    if (failing.contains('pub')) throw http.ClientException('no network');
    final name = req.url.pathSegments[2];
    if (path.endsWith('/metrics')) {
      return json({
        'score': {'grantedPoints': 150, 'maxPoints': 160},
        'scorecard': {
          'packageVersion': scored.contains(name) ? '1.1.0' : '1.0.0',
          'panaReport': {'reportStatus': 'success'},
        },
      });
    }
    if (path.endsWith('/score')) {
      return json({'grantedPoints': 150, 'maxPoints': 160});
    }
    if (path.endsWith('/publisher') || path.endsWith('/advisories')) {
      return json({});
    }
    return json({
      'name': name,
      'latest': {'version': live.contains(name) ? '1.1.0' : '1.0.0'},
      'versions': [
        {'version': '1.0.0'},
        if (live.contains(name)) {'version': '1.1.0'},
      ],
    });
  }

  late final httpClient = MockClient(_answer);
  final processes = FakeProcessRunner();
  late final pub = PubDevClient(
    httpClient: httpClient,
    cache: DiskCache(enabled: false),
  );
  late final github = GithubClient(
    processRunner: processes,
    httpClient: httpClient,
    env: const {'GH_TOKEN': 'test-token'},
  );
  late final tracker = trackerWith(const {});
  ReleaseTracker trackerWith(Map<String, String> env) =>
      ReleaseTracker(github: github, pubDevClient: pub, env: env);

  WorkspaceInfo get workspace => const WorkspaceResolver().resolve(root.path);
  ReleaseSetup get setup =>
      ReleaseSetup.detect(workspace, PubpilotConfig.load(root.path, env: {}));

  Future<ReleaseRun> findRun() async =>
      (await tracker.findRun(workspace, setup, 'v1.1.0'))!;

  final out = StringBuffer();
  final err = StringBuffer();

  Future<int> cli(List<String> args) {
    out.clear();
    err.clear();
    return PubpilotCli(
      io: CliIo(out: out, err: err),
      processRunner: processes,
      pubDevClient: pub,
      githubClient: github,
      env: const {},
    ).run([...args, '--path', root.path]);
  }

  Map<String, Object?> get outJson =>
      jsonDecode(out.toString()) as Map<String, Object?>;

  PublisherService publisher() => PublisherService(
    preflightService: PreflightService(
      pubDevClient: pub,
      processRunner: processes,
      releaseTracker: tracker,
    ),
    pubDevClient: pub,
    authInspector: AuthInspector(processRunner: processes),
    processRunner: processes,
    releaseTracker: tracker,
  );

  Iterable<String> get gitWrites => processes.calls
      .where((c) => c.executable == 'git' && c.arguments.first != 'status')
      .map((c) => c.commandLine);
}

void main() {
  late Directory root;
  late _World world;

  void writeWorkflow(String text, [String name = 'release.yml']) {
    File(p.join(root.path, '.github', 'workflows', name))
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('pubpilot_release_');
    createFixtureWorkspace(root);
    writeWorkflow(_workflow);
    world = _World(root);
  });

  tearDown(() {
    // pubpilot must never approve, cancel, rerun or change anything.
    expect(
      world.requests.map((r) => r.method).toSet(),
      anyOf({'GET'}, isEmpty),
    );
    root.deleteSync(recursive: true);
  });

  group('ReleaseSetup', () {
    test('reads the shared tag, environment and order from the workflow', () {
      final setup = world.setup;
      expect(setup.tagPattern, 'v{{version}}');
      expect(setup.tagPatternSource, 'workflow');
      expect(setup.sharedTag, isTrue);
      expect(setup.environment, 'pub.dev');
      expect(setup.workflows.single.publishOrder, ['core', 'app_ext']);
      expect(setup.packagesByTag(world.workspace).keys, ['v1.1.0']);
      expect(setup.warnings, isEmpty);
    });

    test('keeps one tag per package when the workflow wants that', () {
      writeWorkflow(
        const OidcWorkflowGenerator().generate(world.workspace).yaml,
      );
      expect(world.setup.tagPattern, '{{name}}-v{{version}}');
      expect(world.setup.sharedTag, isFalse);
      expect(world.setup.warnings, isEmpty);
    });

    test('agrees with the shared workflow pubpilot generates itself', () {
      writeWorkflow(
        const OidcWorkflowGenerator()
            .generate(world.workspace, tagPattern: 'release-v{{version}}')
            .yaml,
      );
      expect(world.setup.tagPattern, 'release-v{{version}}');
      expect(world.setup.warnings, isEmpty);
    });

    test('uses the default without a workflow, or with a dry-run one', () {
      writeWorkflow(_workflow.replaceAll('--force', '--dry-run'));
      expect(world.setup.workflows, isEmpty);
      expect(world.setup.tagPattern, '{{name}}-v{{version}}');
      expect(world.setup.tagPatternSource, 'default');
    });

    test('warns about a wrong tag, order, left-out package and drift', () {
      File(
        p.join(root.path, 'pubpilot.yaml'),
      ).writeAsStringSync("tag_pattern: '{{name}}-{{version}}'\n");
      expect(
        world.setup.warnings,
        contains(contains('does not start any publish workflow')),
      );
      File(p.join(root.path, 'pubpilot.yaml')).deleteSync();

      writeWorkflow(_workflow.replaceAll('core app_ext', 'app_ext core'));
      expect(world.setup.warnings.single, contains('app_ext before core'));

      writeWorkflow(_workflow.replaceAll('core app_ext', 'core'));
      expect(world.setup.warnings.single, contains('do not name app_ext'));

      writeWorkflow(_workflow);
      writeWorkflow(_workflow, 'second.yml');
      expect(world.setup.warnings.single, contains('2 publish workflows'));
      File(
        p.join(root.path, '.github', 'workflows', 'second.yml'),
      ).deleteSync();

      createFixtureWorkspace(root, coreVersion: '1.2.0');
      expect(world.setup.warnings.single, contains('versions differ'));
    });

    test('follows the tag filter syntax of GitHub', () {
      bool starts(List<String> globs, String tag) =>
          PublishWorkflow(file: 'x', tagTriggers: globs).startsOn(tag);
      expect(starts(['v[0-9]+.[0-9]+.[0-9]+*'], 'v10.2.3-dev.1'), isTrue);
      expect(starts(['v[0-9]+.[0-9]+.[0-9]+'], 'v1.2.3-dev'), isFalse);
      expect(starts(['v*'], 'v1/x'), isFalse);
      expect(starts(['v**'], 'v1/x'), isTrue);
      expect(starts(['v*', '!v1*'], 'v1.0.0'), isFalse);
      expect(starts(['v['], 'v1.0.0'), isFalse);
    });
  });

  group('ReleaseTracker.findRun', () {
    test('names the environment, link and steps when it waits', () async {
      world.waitForApproval();
      final run = await world.findRun();
      expect(run.state, ReleaseRunState.waitingForApproval);
      expect(run.url, _runUrl);
      expect(run.environments, ['pub.dev']);
      expect(run.reviewers, ['octocat']);
      expect(run.approvalSteps, [
        'Open $_runUrl',
        'Click "Review deployments".',
        'Tick "pub.dev".',
        'Click "Approve and deploy".',
      ]);
    });

    test('falls back to the workflow environment while waiting', () async {
      world.setRun('waiting');
      final run = await world.findRun();
      expect(run.state, ReleaseRunState.waitingForApproval);
      expect(run.environments, ['pub.dev']);
    });

    test('tells queued, running and timer waits from approval', () async {
      world.setRun('queued');
      expect((await world.findRun()).message, 'The run is queued.');
      world.setRun('in_progress');
      expect((await world.findRun()).message, 'The run is working.');
      world
        ..setRun('waiting')
        ..pending = [
          {
            'environment': {'name': 'pub.dev'},
            'wait_timer': 30,
            'reviewers': const <Object?>[],
          },
        ];
      final run = await world.findRun();
      expect(run.state, ReleaseRunState.running);
      expect(run.message, contains('timer'));
    });

    test('tells failed, rejected, cancelled and done apart', () async {
      world
        ..setRun('completed', 'failure')
        ..jobs = [
          {'name': 'publish', 'conclusion': 'failure', 'steps': <Object?>[]},
        ]
        ..approvals = [
          {
            'state': 'rejected',
            'environments': [
              {'name': 'pub.dev'},
            ],
          },
        ];
      var run = await world.findRun();
      expect(run.state, ReleaseRunState.rejected);
      expect(run.message, contains('"pub.dev"'));

      world.jobs = [
        {
          'name': 'publish',
          'conclusion': 'failure',
          'steps': [
            {'name': 'Checkout', 'conclusion': 'success'},
            {'name': 'Publish', 'conclusion': 'failure'},
          ],
        },
      ];
      run = await world.findRun();
      expect(run.state, ReleaseRunState.failed);
      expect(run.failedJobs, ['publish > Publish']);

      world.setRun('completed', 'cancelled');
      expect((await world.findRun()).state, ReleaseRunState.cancelled);
      world.setRun('completed', 'success');
      expect((await world.findRun()).state, ReleaseRunState.done);
    });

    test('tells a missing tag from a tag without a run', () async {
      expect((await world.findRun()).state, ReleaseRunState.starting);
      world.tagExists = false;
      expect((await world.findRun()).state, ReleaseRunState.notStarted);
    });

    test('reports GitHub problems as unknown instead of failing', () async {
      world.failing.add('github');
      expect((await world.findRun()).state, ReleaseRunState.unknown);
      world.failing.clear();
      for (final status in [401, 404, 500]) {
        world.githubStatus = status;
        expect((await world.findRun()).state, ReleaseRunState.unknown);
      }
    });
  });

  group('ReleaseTracker.follow', () {
    Future<ReleaseReport> follow(
      void Function(int step) onSleep, {
      bool stopOnApproval = false,
      bool waitForScore = false,
      List<String>? messages,
    }) {
      var step = 0;
      return world.tracker.follow(
        world.workspace,
        world.setup,
        timeout: const Duration(minutes: 5),
        pollInterval: const Duration(seconds: 10),
        stopOnApproval: stopOnApproval,
        waitForScore: waitForScore,
        onChange: (r) => messages?.add(r.state),
        sleep: (_) async => onSleep(++step),
      );
    }

    test(
      'goes from approval to live and scored, over network errors',
      () async {
        world.waitForApproval();
        final messages = <String>[];
        final report = await follow(
          (step) {
            switch (step) {
              case 1:
                world.failing.addAll(['github', 'pub']);
              case 2:
                world
                  ..failing.clear()
                  ..pending = []
                  ..setRun('in_progress');
              case 3:
                world.live.add('core');
              case 4:
                world.setRun('completed', 'success');
              case 5:
                world.live.add('app_ext');
              case 6:
                world.scored.addAll(['core', 'app_ext']);
            }
          },
          waitForScore: true,
          messages: messages,
        );
        expect(messages, [
          'waiting_for_approval',
          'running',
          'running',
          'indexing',
          'live',
        ]);
        expect(report.exitCode, ExitCodes.ok);
        expect(
          report.releases.single.packages.map((p) => p.score!.grantedPoints),
          [150, 150],
        );
      },
    );

    test('waiting until the timeout is reported as waiting', () async {
      world.waitForApproval();
      final report = await follow((_) {});
      expect(report.releases.single.state, 'waiting_for_approval');
      expect(report.exitCode, ExitCodes.authOrConfirmationRequired);
    });

    test('can return as soon as approval is needed', () async {
      world.waitForApproval();
      var slept = 0;
      await follow((_) => slept++, stopOnApproval: true);
      expect(slept, 0);
    });

    test('stops on a failed run and names the missing packages', () async {
      world
        ..setRun('completed', 'failure')
        ..live.add('core');
      final report = await follow((_) => fail('must not keep polling'));
      expect(report.exitCode, ExitCodes.error);
      expect(report.releases.single.message, contains('missing: app_ext'));
    });

    test('a finished run with slow pub.dev is a timeout', () async {
      world.setRun('completed', 'success');
      final report = await follow((_) {});
      expect(report.releases.single.state, 'indexing');
      expect(report.exitCode, ExitCodes.timeout);
    });

    test('asks GitHub rarely when there is no login', () async {
      world.setRun('in_progress');
      final tracker = ReleaseTracker(
        github: GithubClient(
          processRunner: world.processes,
          httpClient: world.httpClient,
          env: const {},
        ),
        pubDevClient: world.pub,
        env: const {},
      );
      await tracker.follow(
        world.workspace,
        world.setup,
        timeout: const Duration(minutes: 2),
        pollInterval: const Duration(seconds: 5),
        sleep: (_) async {},
      );
      final runLists = world.requests.where(
        (r) => r.url.path.endsWith('/actions/runs'),
      );
      // 25 polls, but GitHub is asked at most once per minute.
      expect(runLists.length, inInclusiveRange(2, 3));
    });
  });

  group('GithubClient through gh', () {
    late FakeProcessRunner runner;

    GithubClient client(int exitCode, {String out = '', String err = ''}) =>
        GithubClient(
          processRunner:
              runner = FakeProcessRunner(
                availableExecutables: const {'gh'},
                handler:
                    (inv) => ProcessRunResult(
                      executable: inv.executable,
                      arguments: inv.arguments,
                      exitCode: exitCode,
                      stdout: out,
                      stderr: err,
                      duration: Duration.zero,
                    ),
              ),
          httpClient: MockClient((_) async => http.Response('{"via":1}', 200)),
          env: const {},
        );

    test('only sends GET and maps errors', () async {
      expect(await client(0, out: '{"a":1}').get('x', query: {'b': 'c'}), {
        'a': 1,
      });
      expect(runner.calls.single.commandLine, 'gh api --method GET x -f b=c');
      expect(await client(1, err: 'gh: Not Found (HTTP 404)').get('x'), isNull);
      Matcher fails({required bool transient}) => throwsA(
        isA<GithubException>().having((e) => e.transient, 'retry', transient),
      );
      expect(
        () => client(1, err: 'gh: Bad credentials (HTTP 401)').get('x'),
        fails(transient: false),
      );
      expect(
        () => client(1, err: 'API rate limit exceeded (HTTP 403)').get('x'),
        fails(transient: true),
      );
      expect(
        () => client(1, err: 'error connecting to api.github.com').get('x'),
        fails(transient: true),
      );
    });

    test('falls back to HTTPS when gh is not logged in', () async {
      final github = client(4, err: 'please run: gh auth login');
      expect(await github.get('x'), {'via': 1});
      expect(github.isAnonymous, isTrue);
    });
  });

  group('preflight, plan and publish', () {
    CheckItem tagCheck(PackagePreflightReport report) =>
        report.checks.firstWhere((c) => c.id == 'release_tag');

    Future<PackagePreflightReport> preflight({
      Map<String, String> env = const {},
    }) async {
      final report = await PreflightService(
        pubDevClient: world.pub,
        processRunner: world.processes,
        releaseTracker: world.trackerWith(env),
      ).runWorkspace(
        world.workspace,
        targets: world.workspace.publishablePackages,
      );
      return report.packages.first;
    }

    test('preflight blocks a second release of a running version', () async {
      world.waitForApproval();
      final report = await preflight();
      expect(report.ready, isFalse);
      expect(tagCheck(report).status, 'fail');
      expect(tagCheck(report).message, contains(_runUrl));

      // The release run itself may call pubpilot.
      final own = await preflight(env: {'GITHUB_RUN_ID': '$_runId'});
      expect(own.ready, isTrue);
      expect(tagCheck(own).status, 'pass');
    });

    test('preflight passes for a new tag and warns when unsure', () async {
      world.tagExists = false;
      expect(tagCheck(await preflight()).status, 'pass');
      world.failing.add('github');
      final report = await preflight();
      expect(tagCheck(report).status, 'warn');
      expect(report.ready, isTrue);
    });

    test('preflight names what lowers the score', () async {
      world.tagExists = false;
      Directory(
        p.join(root.path, 'packages', 'app_ext', 'example'),
      ).deleteSync(recursive: true);
      final report = await preflight();
      final score = report.checks.firstWhere((c) => c.id == 'score');
      expect(score.status, 'warn');
      expect(score.message, contains('150/160'));
      expect(score.message, contains('Add an example/ directory'));
    });

    test('plan uses the shared tag and the existing workflow', () async {
      world.tagExists = false;
      expect(await world.cli(['plan', '--json']), ExitCodes.ok);
      final packages =
          (world.outJson['packages']! as List).cast<Map<String, Object?>>();
      expect(packages.map((p) => p['gitTag']).toSet(), {'v1.1.0'});
      expect(packages.map((p) => p['recommendedMode']).toSet(), {'oidc'});
      expect(packages.first['note'], contains('release.yml'));
    });

    test('plan says to wait when the release is under way', () async {
      world.waitForApproval();
      expect(await world.cli(['plan']), ExitCodes.ok);
      final text = world.out.toString();
      expect(text, contains('wait-for-running-release'));
      expect(text, isNot(contains('mode: oidc')));
      expect(text, contains('Tick "pub.dev".'));
    });

    test('publish pushes the shared tag once and waits for its run', () async {
      world.tagExists = false;
      final service = world.publisher();
      final report = await service.publish(
        workspace: world.workspace,
        targets: world.workspace.publishablePackages,
        env: const {},
        options: PublishOptions(
          confirm: true,
          watch: true,
          stopOnApproval: true,
          watchTimeout: const Duration(seconds: 1),
          onChange: (_) {},
        ),
      );
      expect(world.gitWrites, [
        'git tag -a v1.1.0 -m Release core 1.1.0, app_ext 1.1.0',
        'git push origin v1.1.0',
      ]);
      // No run showed up within the timeout: not a crash, and not a success.
      expect(report.exitCode, ExitCodes.timeout);
    });

    test('publish reports waiting, failure and success per package', () async {
      Future<PublishReport> publish(void Function() afterPush) {
        world.tagExists = false;
        final processes = FakeProcessRunner(
          handler: (inv) {
            if (inv.commandLine.startsWith('git push')) afterPush();
            return ProcessRunResult(
              executable: inv.executable,
              arguments: inv.arguments,
              exitCode: 0,
              stdout: '',
              stderr: '',
              duration: Duration.zero,
            );
          },
        );
        return PublisherService(
          preflightService: PreflightService(
            pubDevClient: world.pub,
            processRunner: processes,
            releaseTracker: world.tracker,
          ),
          pubDevClient: world.pub,
          authInspector: AuthInspector(processRunner: processes),
          processRunner: processes,
          releaseTracker: world.tracker,
        ).publish(
          workspace: world.workspace,
          targets: world.workspace.publishablePackages,
          env: const {},
          options: const PublishOptions(
            confirm: true,
            watch: true,
            stopOnApproval: true,
          ),
        );
      }

      var report = await publish(world.waitForApproval);
      expect(report.outcomes.map((o) => o.status).toSet(), {
        'waiting_for_approval',
      });
      expect(report.exitCode, ExitCodes.authOrConfirmationRequired);
      expect(CliRenderer.publish(report), contains('WAITING FOR APPROVAL'));

      world.run = null;
      report = await publish(() => world.setRun('completed', 'failure'));
      expect(report.outcomes.map((o) => o.status).toSet(), {'failed'});
      expect(report.exitCode, ExitCodes.error);

      world.run = null;
      report = await publish(() {
        world.setRun('completed', 'success');
        world.live.addAll(['core', 'app_ext']);
      });
      expect(report.exitCode, ExitCodes.ok);
    });

    test('publish holds back later tags while one waits', () async {
      File(
        p.join(root.path, 'pubpilot.yaml'),
      ).writeAsStringSync("tag_pattern: '{{name}}-v{{version}}'\n");
      writeWorkflow(
        const OidcWorkflowGenerator().generate(world.workspace).yaml,
      );
      final report = await world.publisher().publish(
        workspace: world.workspace,
        targets: world.workspace.publishablePackages,
        env: const {},
        options: const PublishOptions(
          confirm: true,
          watchTimeout: Duration(milliseconds: 1),
        ),
      );
      expect(world.gitWrites.where((c) => c.startsWith('git push')), [
        'git push origin core-v1.1.0',
      ]);
      expect(
        {for (final o in report.outcomes) o.packageName: o.status},
        {'core': 'timed_out', 'app_ext': 'blocked'},
      );
    });

    test('publish refuses a used tag and a tag that starts nothing', () async {
      Future<void> refuses(String reason, {String? only}) => expectLater(
        world.publisher().publish(
          workspace: world.workspace,
          targets: const WorkspaceResolver().selectPackages(
            world.workspace,
            packageName: only,
          ),
          env: const {},
          options: const PublishOptions(confirm: true),
        ),
        throwsA(
          isA<GateFailedException>().having(
            (e) => e.message,
            'message',
            contains(reason),
          ),
        ),
      );
      world.tagExists = false;
      await refuses('also releases app_ext', only: 'core');
      world.setRun('completed', 'failure');
      await refuses('already on GitHub');
      File(
        p.join(root.path, 'pubpilot.yaml'),
      ).writeAsStringSync("tag_pattern: 'x{{version}}'\n");
      await refuses('would start no publish workflow');
      expect(world.gitWrites, isEmpty);
    });
  });

  group('CLI and MCP', () {
    test('watch without arguments follows the release', () async {
      world.waitForApproval();
      expect(
        await world.cli(['watch', '--stop-on-approval', '--json']),
        ExitCodes.authOrConfirmationRequired,
      );
      final release = (world.outJson['releases']! as List).single as Map;
      expect(release['state'], 'waiting_for_approval');
      expect(((release['run'] as Map)['approval'] as Map)['url'], _runUrl);
      expect(world.err.toString(), contains('Review deployments'));

      world
        ..setRun('completed', 'success')
        ..live.addAll(['core', 'app_ext'])
        ..scored.addAll(['core', 'app_ext']);
      expect(await world.cli(['watch']), ExitCodes.ok);
      expect(
        world.out.toString(),
        contains('core 1.1.0: live | score 150/160'),
      );
    });

    test('watch --tag checks the tag, and one argument is wrong', () async {
      world.tagExists = false;
      expect(await world.cli(['watch', '--tag', 'v2.0.0']), ExitCodes.notFound);
      expect(world.out.toString(), contains('core 2.0.0: not live yet'));
      expect(await world.cli(['watch', '--tag', 'nope']), ExitCodes.usage);
      expect(await world.cli(['watch', 'core']), ExitCodes.usage);
    });

    test('status shows the run, and nothing for GitHub offline', () async {
      world.waitForApproval();
      expect(await world.cli(['status']), ExitCodes.ok);
      expect(world.out.toString(), contains('WAITING FOR APPROVAL (0/2 live)'));
      world.requests.clear();
      expect(await world.cli(['status', '--offline']), ExitCodes.ok);
      expect(world.requests, isEmpty);
    });

    test('oidc init does not add a second publish workflow', () async {
      final second = File(
        p.join(root.path, '.github', 'workflows', 'publish.yml'),
      );
      expect(await world.cli(['oidc', 'init', '--write']), ExitCodes.ok);
      expect(world.out.toString(), contains('already publishes with'));
      expect(second.existsSync(), isFalse);
      await world.cli(['oidc', 'init', '--write', '--force']);
      expect(second.existsSync(), isTrue);
    });

    test('MCP watch_version and workspace_status report approval', () async {
      world.waitForApproval();
      final tools = PubpilotMcpTools(
        defaultPath: root.path,
        pubDevClient: world.pub,
        processRunner: world.processes,
        releaseTracker: world.tracker,
      );
      final watched = await tools.watchVersion(const {});
      expect(watched, contains('"waiting_for_approval"'));
      expect(watched, contains(_runUrl));
      expect(
        await tools.workspaceStatus(const {}),
        contains('"waiting_for_approval"'),
      );
      expect(
        () => tools.watchVersion(const {'package': 'core'}),
        throwsA(isA<UsageException>()),
      );
    });

    test('watching one package explains a waiting release', () async {
      world.waitForApproval();
      final error = await world.tracker.explainMissingVersion(
        const WorkspaceResolver(),
        root.path,
        'core',
        '1.1.0',
      );
      expect(error!.exitCode, ExitCodes.authOrConfirmationRequired);
      expect(error.message, contains('Approve and deploy'));
      expect(jsonEncode(error.toJson()), contains(_runUrl));
      expect(
        await world.tracker.explainMissingVersion(
          const WorkspaceResolver(),
          root.path,
          'core',
          '9.9.9',
        ),
        isNull,
      );
    });
  });

  group('PubDevClient.waitForVersion', () {
    test('survives network errors and waits for the right score', () async {
      world.failing.add('pub');
      var step = 0;
      final result = await world.pub.waitForVersion(
        'core',
        '1.1.0',
        waitForScore: true,
        sleep: (_) async {
          switch (++step) {
            case 1:
              world.failing.clear();
            case 2:
              world.live.add('core');
            case 3:
              world.scored.add('core');
          }
        },
      );
      expect(result.attempts, 4);
      expect(result.scoreReady, isTrue);
    });

    test('names the last network error when it times out', () async {
      world.failing.add('pub');
      await expectLater(
        world.pub.waitForVersion('core', '1.1.0', sleep: (_) async {}),
        throwsA(
          isA<PubpilotTimeoutException>().having(
            (e) => e.message,
            'message',
            contains('Last error'),
          ),
        ),
      );
    });
  });
}
