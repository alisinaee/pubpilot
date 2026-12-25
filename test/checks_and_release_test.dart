import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:pubpilot/pubpilot.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('DryRunParser & PanaRunner', () {
    test('parses pub publish --dry-run files, warnings, errors, and size', () {
      const output = '''
Publishing sample_pkg 1.0.0 to https://pub.dev:
├── CHANGELOG.md (<1 KB)
├── LICENSE (1 KB)
├── lib/
│   └── sample_pkg.dart (2 KB)
└── pubspec.yaml (<1 KB)

Package validation found the following potential issue:
* Your pubspec.yaml is missing a repository field.

Total compressed archive size: 12 KB.
Package has 1 warning.
''';
      final result = DryRunParser.parse(output, exitCode: 65);
      expect(result.passed, isTrue);
      expect(result.warnings, [
        'Your pubspec.yaml is missing a repository field.',
      ]);
      expect(result.errors, isEmpty);
      expect(result.totalCompressedBytes, 12 * 1024);
      expect(
        result.includedFiles,
        containsAll(['CHANGELOG.md', 'lib/sample_pkg.dart', 'pubspec.yaml']),
      );

      // Also handles Dart 3.12+ directory lines without trailing slash.
      const dart312 = '''
Publishing pubpilot 0.1.0 to https://pub.dev:
├── lib
│   ├── pubpilot.dart (1 KB)
│   └── src
│       └── core.dart (2 KB)
└── pubspec.yaml (<1 KB)
Total compressed archive size: 10 KB.
Package has 0 warnings.
''';
      final r312 = DryRunParser.parse(dart312, exitCode: 0);
      expect(r312.passed, isTrue);
      expect(r312.includedFiles, [
        'lib/pubpilot.dart',
        'lib/src/core.dart',
        'pubspec.yaml',
      ]);
    });

    test(
      'parses real pana JSON and falls back cleanly to static rubric when pana is absent',
      () async {
        const samplePana = '''
{
  "scores": {"grantedPoints": 150, "maxPoints": 160},
  "report": {
    "sections": [
      {"id": "convention", "title": "Follow Dart file conventions", "grantedPoints": 30, "maxPoints": 30, "status": "passed"},
      {"id": "documentation", "title": "Provide documentation", "grantedPoints": 10, "maxPoints": 20, "status": "partial"}
    ]
  }
}
''';
        final parsed = PanaRunner.parsePanaJson(samplePana);
        expect(parsed, isNotNull);
        expect(parsed!.source, 'pana');
        expect(parsed.grantedPoints, 150);
        expect(parsed.recommendations.length, 1);

        final dir = Directory.systemTemp.createTempSync('pubpilot_rubric_');
        addTearDown(() => dir.deleteSync(recursive: true));
        createFixturePackage(dir, name: 'rubric_pkg', version: '1.0.0');
        final ws = const WorkspaceResolver().resolve(dir.path);

        final fallbackRunner = PanaRunner(
          processRunner: FakeProcessRunner(
            availableExecutables: const {'dart', 'git'},
          ),
        );
        final score = await fallbackRunner.evaluate(
          ws.publishablePackages.first,
          formatPassed: true,
          analyzePassed: true,
        );
        expect(score.source, 'static-rubric');
        expect(score.panaInstalled, isFalse);
        expect(score.grantedPoints, 160);
      },
    );
  });

  group('VersionBumper', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pubpilot_bump_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test(
      'preserves YAML comments via yaml_edit, syncs sibling deps, and promotes Unreleased',
      () {
        File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: _ws
publish_to: none
environment:
  sdk: ^3.7.0
workspace:
  - packages/*
''');
        createFixturePackage(
          Directory(p.join(tempDir.path, 'packages', 'core')),
          name: 'core',
          version: '1.0.0',
          extraPubspecHeaderComment: '# IMPORTANT HEADER COMMENT',
          changelogBody:
              '# Changelog\n\n## Unreleased\n\n- Added cool feature.\n\n## 1.0.0\n\n- Initial.\n',
        );
        createFixturePackage(
          Directory(p.join(tempDir.path, 'packages', 'ext')),
          name: 'ext',
          version: '1.0.0',
          dependencies: {'core': '^1.0.0'},
        );

        final ws = const WorkspaceResolver().resolve(tempDir.path);
        final targets = const WorkspaceResolver().selectPackages(ws);

        // Dry-run does not modify disk.
        final preview = const VersionBumper().bump(
          workspace: ws,
          targets: targets,
          spec: 'minor',
          apply: false,
        );
        expect(preview.applied, isFalse);
        expect(preview.items.first.nextVersion, '1.1.0');
        expect(
          File(
            p.join(tempDir.path, 'packages', 'core', 'pubspec.yaml'),
          ).readAsStringSync(),
          contains('version: 1.0.0'),
        );

        // Apply updates files losslessly.
        final applied = const VersionBumper().bump(
          workspace: ws,
          targets: targets,
          spec: 'minor',
          apply: true,
        );
        expect(applied.applied, isTrue);

        final corePubspec =
            File(
              p.join(tempDir.path, 'packages', 'core', 'pubspec.yaml'),
            ).readAsStringSync();
        expect(corePubspec, contains('# IMPORTANT HEADER COMMENT'));
        expect(corePubspec, contains('version: 1.1.0'));

        final extPubspec =
            File(
              p.join(tempDir.path, 'packages', 'ext', 'pubspec.yaml'),
            ).readAsStringSync();
        expect(extPubspec, contains('version: 1.1.0'));
        expect(extPubspec, contains('core: ^1.1.0'));

        final coreChangelog =
            File(
              p.join(tempDir.path, 'packages', 'core', 'CHANGELOG.md'),
            ).readAsStringSync();
        expect(
          coreChangelog,
          contains('## Unreleased\n\n## 1.1.0\n\n- Added cool feature.'),
        );
      },
    );
  });

  group('VersionBumper changelog notes', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pubpilot_note_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    String bump(String changelog, {String? note}) {
      createFixturePackage(tempDir, name: 'demo_pkg', changelogBody: changelog);
      final ws = const WorkspaceResolver().resolve(tempDir.path);
      const VersionBumper().bump(
        workspace: ws,
        targets: ws.publishablePackages,
        spec: 'patch',
        apply: true,
        changelogNote: note,
      );
      return File(p.join(tempDir.path, 'CHANGELOG.md')).readAsStringSync();
    }

    const existing =
        '# Changelog\n\n## Unreleased\n\n- Old.\n\n## 1.0.0\n\n- Initial.\n';

    test('appends an explicit note below existing Unreleased content', () {
      expect(
        bump(existing, note: '- New.'),
        '# Changelog\n\n## Unreleased\n\n## 1.0.1\n\n- Old.\n- New.\n\n'
        '## 1.0.0\n\n- Initial.\n',
      );
    });

    test('adds no default text to existing Unreleased content', () {
      expect(bump(existing), isNot(contains('Release 1.0.1')));
    });

    test('treats ### subsections as Unreleased content, with CRLF', () {
      final result = bump(
        '## Unreleased\r\n\r\n### Added\r\n\r\n- Old.\r\n',
        note: '- New.',
      );
      expect(
        result,
        '## Unreleased\r\n\r\n## 1.0.1\r\n\r\n### Added\r\n\r\n- Old.\r\n'
        '- New.\r\n',
      );
    });
  });

  group('PreflightService & PublisherService', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pubpilot_pub_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    PubDevClient mockPubClient({
      required bool exists,
      String latest = '1.0.0',
    }) {
      final client = MockClient((req) async {
        if (!exists) return http.Response('Not Found', 404);
        if (req.url.path.endsWith('/score')) {
          return http.Response(
            jsonEncode({
              'grantedPoints': 160,
              'maxPoints': 160,
              'likeCount': 5,
              'downloadCount30Days': 50,
              'tags': const <String>[],
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'name': 'demo_pkg',
            'latest': {'version': latest},
            'versions': [
              {'version': latest, 'retracted': false},
            ],
          }),
          200,
        );
      });
      return PubDevClient(
        httpClient: client,
        cache: DiskCache(
          directory: Directory(p.join(tempDir.path, '.cache')),
          enabled: false,
        ),
      );
    }

    test(
      'blocks duplicate version during preflight and blocks OIDC on first publish',
      () async {
        createFixturePackage(tempDir, name: 'demo_pkg', version: '1.0.0');
        final ws = const WorkspaceResolver().resolve(tempDir.path);
        final fakeProc = FakeProcessRunner();

        // 1. Duplicate version on pub.dev -> preflight fails.
        final dupPreflight = PreflightService(
          pubDevClient: mockPubClient(exists: true, latest: '1.0.0'),
          processRunner: fakeProc,
        );
        final dupReport = await dupPreflight.runWorkspace(
          ws,
          targets: ws.publishablePackages,
        );
        expect(dupReport.ready, isFalse);
        expect(
          dupReport.packages.first.blockers.any(
            (b) => b.contains('ALREADY published'),
          ),
          isTrue,
        );

        // 2. First publish (404) blocked in OIDC mode with admin URL guidance.
        final firstPubClient = mockPubClient(exists: false);
        final publisher = PublisherService(
          preflightService: PreflightService(
            pubDevClient: firstPubClient,
            processRunner: fakeProc,
          ),
          pubDevClient: firstPubClient,
          authInspector: AuthInspector(processRunner: fakeProc),
          processRunner: fakeProc,
        );

        await expectLater(
          () => publisher.publish(
            workspace: ws,
            targets: ws.publishablePackages,
            options: const PublishOptions(mode: 'oidc', confirm: true),
            env: const {},
          ),
          throwsA(
            isA<GateFailedException>().having(
              (e) => e.message,
              'message',
              contains('never been published'),
            ),
          ),
        );
      },
    );

    test(
      'enforces single confirmation gate and executes OIDC tag push once confirmed',
      () async {
        createFixturePackage(tempDir, name: 'demo_pkg', version: '1.1.0');
        final ws = const WorkspaceResolver().resolve(tempDir.path);
        const OidcWorkflowGenerator().generate(ws, write: true);

        final fakeProc = FakeProcessRunner();
        final pubClient = mockPubClient(exists: true, latest: '1.0.0');
        final publisher = PublisherService(
          preflightService: PreflightService(
            pubDevClient: pubClient,
            processRunner: fakeProc,
          ),
          pubDevClient: pubClient,
          authInspector: AuthInspector(processRunner: fakeProc),
          processRunner: fakeProc,
        );

        // Missing confirm -> throws AuthOrConfirmationException (exit code 5).
        await expectLater(
          () => publisher.publish(
            workspace: ws,
            targets: ws.publishablePackages,
            options: const PublishOptions(mode: 'auto', confirm: false),
            env: const {},
          ),
          throwsA(
            isA<AuthOrConfirmationException>().having(
              (e) => e.exitCode,
              'exitCode',
              ExitCodes.authOrConfirmationRequired,
            ),
          ),
        );

        // Confirmed -> creates and pushes exact git tag `v1.1.0`.
        final report = await publisher.publish(
          workspace: ws,
          targets: ws.publishablePackages,
          options: const PublishOptions(mode: 'auto', confirm: true),
          env: const {},
        );
        expect(report.allSucceeded, isTrue);
        expect(report.outcomes.first.status, 'tag_pushed');
        expect(report.outcomes.first.gitTag, 'v1.1.0');
        expect(
          fakeProc.calls.any(
            (c) => c.commandLine.contains('git tag -a v1.1.0'),
          ),
          isTrue,
        );
        expect(
          fakeProc.calls.any((c) => c.commandLine == 'git push origin v1.1.0'),
          isTrue,
        );
      },
    );

    test('creates and pushes a shared tag once for all packages', () async {
      createFixtureWorkspace(tempDir, tagPattern: 'v{{version}}');
      final ws = const WorkspaceResolver().resolve(tempDir.path);
      // 1.0.0 exists for preflight; 1.1.0 is live once the tag is pushed.
      final fakeProc = FakeProcessRunner();
      final waited = <String>[];
      final pubClient = PubDevClient(
        httpClient: MockClient((req) async {
          final pushed = fakeProc.calls.any(
            (c) => c.commandLine.startsWith('git push'),
          );
          if (pushed) waited.add(req.url.path);
          return http.Response(
            jsonEncode({
              'name': 'core',
              'latest': {'version': pushed ? '1.1.0' : '1.0.0'},
              'versions': [
                {'version': '1.0.0'},
                if (pushed) {'version': '1.1.0'},
              ],
            }),
            200,
          );
        }),
        cache: DiskCache(enabled: false),
      );
      final publisher = PublisherService(
        preflightService: PreflightService(
          pubDevClient: pubClient,
          processRunner: fakeProc,
        ),
        pubDevClient: pubClient,
        authInspector: AuthInspector(processRunner: fakeProc),
        processRunner: fakeProc,
      );

      final report = await publisher.publish(
        workspace: ws,
        targets: ws.publishablePackages,
        options: const PublishOptions(mode: 'oidc', confirm: true, watch: true),
        env: const {},
      );

      expect(report.outcomes.map((o) => o.packageName), ['core', 'app_ext']);
      expect(report.outcomes.map((o) => o.status).toSet(), {'tag_pushed'});
      expect(waited, contains('/api/packages/core'));
      final git = [
        for (final c in fakeProc.calls)
          if (c.executable == 'git' &&
              (c.arguments.first == 'tag' || c.arguments.first == 'push'))
            c.commandLine,
      ];
      expect(git, [
        'git tag -a v1.1.0 -m Release core 1.1.0, app_ext 1.1.0',
        'git push origin v1.1.0',
      ]);
    });
  });
}
