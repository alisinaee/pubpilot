import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:pubpilot/pubpilot.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('OutdatedService', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pubpilot_outdated_');
      createFixturePackage(tempDir, name: 'outdated_demo', version: '1.0.0');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test(
      'parses outdated JSON, detects risks, filters direct-only, and sets exit code 4 on risk',
      () async {
        final sampleJson = jsonEncode({
          'packages': [
            {
              'package': 'http',
              'kind': 'direct',
              'isDiscontinued': false,
              'isCurrentRetracted': false,
              'isCurrentAffectedByAdvisory': true,
              'current': {'version': '1.2.0'},
              'upgradable': {'version': '1.3.0'},
              'resolvable': {'version': '1.3.0'},
              'latest': {'version': '2.0.0'},
            },
            {
              'package': 'analyzer',
              'kind': 'transitive',
              'isDiscontinued': false,
              'isCurrentRetracted': false,
              'isCurrentAffectedByAdvisory': false,
              'current': {'version': '14.5.0'},
              'upgradable': {'version': '14.5.0'},
              'resolvable': {'version': '14.5.0'},
              'latest': {'version': '14.8.0'},
            },
          ],
        });

        final fakeRunner = FakeProcessRunner(
          handler:
              (inv) => ProcessRunResult(
                executable: inv.executable,
                arguments: inv.arguments,
                exitCode: 0,
                stdout: sampleJson,
                stderr: '',
                duration: const Duration(milliseconds: 5),
              ),
        );

        final ws = const WorkspaceResolver().resolve(tempDir.path);
        final report = await OutdatedService(
          processRunner: fakeRunner,
        ).check(workspace: ws, directOnly: true);
        expect(report.packages.length, 1);
        expect(report.packages.first.name, 'http');
        expect(report.packages.first.isMajorBehind, isTrue);
        expect(report.riskCount, 1);

        final out = StringBuffer();
        final cli = PubpilotCli(
          io: CliIo(out: out, err: StringBuffer()),
          processRunner: fakeRunner,
          pubDevClient: PubDevClient(
            httpClient: MockClient((_) async => http.Response('', 404)),
            cache: DiskCache(
              directory: Directory(p.join(tempDir.path, '.c')),
              enabled: false,
            ),
          ),
        );
        final code = await cli.run([
          'outdated',
          '--path',
          tempDir.path,
          '--json',
        ]);
        expect(code, ExitCodes.gateFailed);
        final decoded = jsonDecode(out.toString()) as Map<String, Object?>;
        expect(decoded['riskCount'], 1);
      },
    );
  });

  group('ReleaseNotesGenerator', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pubpilot_notes_');
      createFixturePackage(
        tempDir,
        name: 'notes_demo',
        version: '1.2.0',
        repository: 'https://github.com/example/notes_demo',
      );
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test(
      'categorizes Conventional Commits, breaking flags, dates, and compare URLs',
      () async {
        final fakeRunner = FakeProcessRunner(
          handler: (inv) {
            if (inv.arguments.contains('describe')) {
              return ProcessRunResult(
                executable: 'git',
                arguments: inv.arguments,
                exitCode: 0,
                stdout: 'v1.1.0\n',
                stderr: '',
                duration: const Duration(milliseconds: 2),
              );
            }
            return ProcessRunResult(
              executable: 'git',
              arguments: inv.arguments,
              exitCode: 0,
              stdout: [
                'aaa1111\x00feat(cli): add outdated command',
                'bbb2222\x00fix: handle empty changelog',
                'ccc3333\x00refactor!: drop legacy config key',
                'ddd4444\x00chore: update lockfile',
              ].join('\n'),
              stderr: '',
              duration: const Duration(milliseconds: 3),
            );
          },
        );

        final ws = const WorkspaceResolver().resolve(tempDir.path);
        final res = await ReleaseNotesGenerator(
          processRunner: fakeRunner,
        ).generate(
          workspace: ws,
          includeDate: true,
          now: DateTime.utc(2026, 12, 25),
        );
        expect(res.fromRef, 'v1.1.0');
        expect(res.date, '2026-12-25');
        expect(res.markdown, contains('## 1.2.0 - 2026-12-25'));
        expect(res.markdown, contains('### Breaking Changes'));
        expect(res.markdown, contains('Drop legacy config key.'));
        expect(res.markdown, contains('### Added'));
        expect(res.markdown, contains('**cli:** Add outdated command.'));
        expect(res.markdown, contains('### Fixed'));
        expect(res.markdown, isNot(contains('### Internal')));
        expect(
          res.compareUrl,
          'https://github.com/example/notes_demo/compare/v1.1.0...HEAD',
        );
      },
    );
  });

  group('2026 Static Rubric & OIDC v6', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pubpilot_rubric26_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test(
      'flags http URL, legacy dart:html, bad topic, missing screenshot, low dartdoc, and missing SwiftPM',
      () {
        createFixturePackage(
          tempDir,
          name: 'my_plugin',
          version: '1.0.0',
          repository: 'http://github.com/example/my_plugin',
        );
        // Append bad topic, missing screenshot, funding http URL, and flutter plugin block.
        final pubspec = File(p.join(tempDir.path, 'pubspec.yaml'));
        final text = pubspec.readAsStringSync().replaceAll(
          '  - tooling',
          '  - Bad_Topic!',
        );
        pubspec.writeAsStringSync('''$text
screenshots:
  - description: Missing image
    path: screenshots/missing.png
funding:
  - http://example.com/sponsor
flutter:
  plugin:
    platforms:
      ios:
        pluginClass: MyPlugin
''');
        File(p.join(tempDir.path, 'lib', 'my_plugin.dart')).writeAsStringSync(
          '''
import 'dart:html';

class UndocumentedOne {}
class UndocumentedTwo {}
''',
        );

        final ws = const WorkspaceResolver().resolve(tempDir.path);
        final pkg = ws.publishablePackages.first;
        final score = PanaRunner.evaluateStaticRubric(
          pkg,
          formatPassed: true,
          analyzePassed: true,
        );

        final joined = score.recommendations.join('\n');
        expect(joined, contains('HTTPS URLs'));
        expect(joined, contains('funding uses http://'));
        expect(joined, contains('Screenshot file not found'));
        expect(joined, contains('dartdoc coverage'));
        expect(joined, contains('Invalid topic "Bad_Topic!"'));
        expect(joined, contains('dart:html'));
        expect(joined, contains('ios/my_plugin/Package.swift'));
        expect(score.grantedPoints, lessThan(160));
      },
    );

    test('generated OIDC workflows use Node 24 actions/checkout@v6', () {
      createFixturePackage(tempDir, name: 'oidc_v6', version: '1.0.0');
      final ws = const WorkspaceResolver().resolve(tempDir.path);
      final res = const OidcWorkflowGenerator().generate(ws);
      expect(res.yaml, contains('actions/checkout@v6'));
      expect(res.yaml, isNot(contains('actions/checkout@v4')));
    });

    test(
      'preflight accepts Keep a Changelog ### subsections under ## version',
      () async {
        createFixturePackage(
          tempDir,
          name: 'cl_pkg',
          version: '1.0.0',
          changelogBody:
              '# Changelog\n\n## 1.0.0\n\n### Added\n\n- First release.\n',
        );
        final ws = const WorkspaceResolver().resolve(tempDir.path);
        final report = await PreflightService(
          pubDevClient: PubDevClient(
            httpClient: MockClient((_) async => http.Response('', 404)),
            cache: DiskCache(
              directory: Directory(p.join(tempDir.path, '.c')),
              enabled: false,
            ),
          ),
          processRunner: FakeProcessRunner(),
        ).runPackage(
          ws,
          ws.publishablePackages.first,
          options: const PreflightOptions(
            skipTests: true,
            skipDryRun: true,
            skipLiveCheck: true,
          ),
        );
        final clCheck = report.checks.firstWhere((c) => c.id == 'changelog');
        expect(clCheck.status, 'pass');
      },
    );
  });
}
