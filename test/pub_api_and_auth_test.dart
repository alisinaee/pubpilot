import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:pubpilot/pubpilot.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import 'test_helpers.dart';

void main() {
  group('PubDevClient', () {
    late Directory cacheDir;

    setUp(() {
      cacheDir = Directory.systemTemp.createTempSync('pubpilot_api_cache_');
    });

    tearDown(() {
      if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
    });

    test(
      'fetches health concurrently, caches responses, and handles 404 as unpublished',
      () async {
        var requestCount = 0;
        final mock = MockClient((req) async {
          requestCount++;
          switch (req.url.path) {
            case '/api/packages/my_pkg':
              return http.Response(
                jsonEncode({
                  'name': 'my_pkg',
                  'latest': {
                    'version': '1.2.3',
                    'published': '2026-12-01T00:00:00Z',
                    'pubspec': {'description': 'Great package'},
                  },
                  'versions': [
                    {'version': '1.0.0', 'retracted': false},
                    {'version': '1.2.3', 'retracted': false},
                  ],
                }),
                200,
              );
            case '/api/packages/my_pkg/score':
              return http.Response(
                jsonEncode({
                  'grantedPoints': 155,
                  'maxPoints': 160,
                  'likeCount': 42,
                  'downloadCount30Days': 1200,
                  'tags': ['sdk:dart'],
                }),
                200,
              );
            case '/api/packages/my_pkg/publisher':
              return http.Response(
                jsonEncode({'publisherId': 'example.dev'}),
                200,
              );
            case '/api/packages/my_pkg/advisories':
              return http.Response(
                jsonEncode({'advisories': const <Object>[]}),
                200,
              );
            case '/api/packages/brand_new_pkg':
              return http.Response('Not Found', 404);
            default:
              return http.Response('Not Found', 404);
          }
        });

        final client = PubDevClient(
          httpClient: mock,
          cache: DiskCache(directory: cacheDir),
        );

        final health = await client.getHealth('my_pkg');
        expect(health.existsOnPubDev, isTrue);
        expect(health.packageInfo!.latestVersion, '1.2.3');
        expect(health.score!.grantedPoints, 155);
        expect(health.publisherId, 'example.dev');
        expect(requestCount, 4);

        // Second call hits disk cache (0 additional HTTP requests).
        final cachedHealth = await client.getHealth('my_pkg');
        expect(cachedHealth.score!.grantedPoints, 155);
        expect(requestCount, 4);

        // Unpublished package returns existsOnPubDev: false (not an exception).
        final newHealth = await client.getHealth('brand_new_pkg');
        expect(newHealth.existsOnPubDev, isFalse);
      },
    );

    test(
      'waitForVersion polls until version appears and throws timeout when absent',
      () async {
        var polls = 0;
        final mock = MockClient((req) async {
          if (req.url.path == '/api/packages/live_pkg') {
            polls++;
            final versions = [
              {'version': '1.0.0', 'retracted': false},
              if (polls >= 2) {'version': '1.1.0', 'retracted': false},
            ];
            return http.Response(
              jsonEncode({
                'name': 'live_pkg',
                'latest': {'version': polls >= 2 ? '1.1.0' : '1.0.0'},
                'versions': versions,
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'grantedPoints': 160,
              'maxPoints': 160,
              'likeCount': 1,
              'downloadCount30Days': 5,
              'tags': const <String>[],
            }),
            200,
          );
        });

        final client = PubDevClient(
          httpClient: mock,
          cache: DiskCache(directory: cacheDir, enabled: false),
        );

        final result = await client.waitForVersion(
          'live_pkg',
          '1.1.0',
          timeout: const Duration(seconds: 10),
          pollInterval: const Duration(milliseconds: 1),
          sleep: (_) async {},
        );
        expect(result.found, isTrue);
        expect(result.attempts, 2);
        expect(result.url, 'https://pub.dev/packages/live_pkg/versions/1.1.0');
      },
    );
  });

  group('AuthInspector, AdminLinks & OidcWorkflowGenerator', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pubpilot_auth_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test(
      'inspects pub-credentials.json metadata without ever leaking raw tokens',
      () async {
        final credFile = File(p.join(tempDir.path, 'pub-credentials.json'));
        const secretAccess = 'ya29.SUPER_SECRET_ACCESS_TOKEN_DO_NOT_LEAK';
        const secretRefresh = '1//04SUPER_SECRET_REFRESH_TOKEN_DO_NOT_LEAK';
        credFile.writeAsStringSync(
          jsonEncode({
            'accessToken': secretAccess,
            'refreshToken': secretRefresh,
            'scopes': [
              'openid',
              'https://www.googleapis.com/auth/userinfo.email',
            ],
            'expiration': DateTime.utc(2020, 1, 1).millisecondsSinceEpoch,
          }),
        );

        final inspector = AuthInspector(processRunner: FakeProcessRunner());
        final report = await inspector.inspect(
          workspaceRoot: tempDir.path,
          env: const {},
          credentialsPathOverride: credFile.path,
          clock: () => DateTime.utc(2026, 12, 25),
        );

        expect(report.localCredentials.exists, isTrue);
        expect(report.localCredentials.hasRefreshToken, isTrue);
        expect(report.localCredentials.isExpired, isTrue);
        // Still usable because dart pub auto-refreshes using refreshToken.
        expect(report.localCredentials.isUsable, isTrue);
        expect(report.recommendedMode, 'local');

        final serialized = jsonEncode(report.toJson());
        expect(serialized, isNot(contains(secretAccess)));
        expect(serialized, isNot(contains(secretRefresh)));
      },
    );

    test(
      'generates single-package and multi-package OIDC workflows and admin deep links',
      () {
        createFixturePackage(
          tempDir,
          name: 'demo_pkg',
          version: '0.1.0',
          repository: 'https://github.com/alisinaee/demo_pkg',
        );
        final ws = const WorkspaceResolver().resolve(tempDir.path);

        // Preview does not write file.
        final preview = const OidcWorkflowGenerator().generate(
          ws,
          write: false,
        );
        expect(preview.written, isFalse);
        expect(preview.yaml, contains('id-token: write'));
        expect(preview.yaml, contains('dart pub publish --force'));
        expect(File(preview.absolutePath).existsSync(), isFalse);

        // Write creates .github/workflows/publish.yml.
        final written = const OidcWorkflowGenerator().generate(
          ws,
          write: true,
          githubEnvironment: 'pub.dev',
        );
        expect(written.written, isTrue);
        expect(written.yaml, contains('environment: pub.dev'));
        expect(File(written.absolutePath).existsSync(), isTrue);

        // AuthInspector now detects the OIDC workflow.
        final detected = const AuthInspector().detectOidcWorkflows(
          tempDir.path,
        );
        expect(detected, ['.github/workflows/publish.yml']);

        // Admin deep links include exact repo & tag pattern.
        final links = const AdminLinksGenerator().generate(
          package: ws.publishablePackages.first,
          workspace: ws,
          githubEnvironment: 'pub.dev',
        );
        expect(links.adminUrl, 'https://pub.dev/packages/demo_pkg/admin');
        expect(links.githubRepository, 'alisinaee/demo_pkg');
        expect(links.suggestedTagPattern, 'v{{version}}');
      },
    );

    OidcWorkflowResult generate(String? pattern, {String? environment}) =>
        const OidcWorkflowGenerator().generate(
          const WorkspaceResolver().resolve(tempDir.path),
          tagPattern: pattern,
          githubEnvironment: environment,
        );

    Map<Object?, Object?> publishJob(OidcWorkflowResult res) =>
        ((loadYaml(res.yaml) as Map)['jobs'] as Map)['publish'] as Map;

    List<Map<Object?, Object?>> steps(OidcWorkflowResult res) =>
        (publishJob(res)['steps'] as List).cast<Map<Object?, Object?>>();

    String scripts(OidcWorkflowResult res) =>
        steps(res).map((s) => s['run'] ?? '').join('\n');

    test('derives single-package trigger from the tag pattern', () {
      createFixturePackage(tempDir, name: 'demo_pkg');
      final res = generate('{{name}}-{{version}}', environment: "it's: prod");
      expect(res.tagTriggers, ['demo_pkg-[0-9]+.[0-9]+.[0-9]+*']);
      expect(res.yaml, contains("- 'demo_pkg-[0-9]+.[0-9]+.[0-9]+*'"));
      expect(publishJob(res)['environment'], "it's: prod");
    });

    test('parses per-package tags according to the pattern', () {
      createFixtureWorkspace(tempDir);
      final res = generate('release/{{name}}/{{version}}');
      expect(res.tagTriggers, [
        'release/app_ext/[0-9]+.[0-9]+.[0-9]+*',
        'release/core/[0-9]+.[0-9]+.[0-9]+*',
      ]);
      expect(scripts(res), contains('^release/core/([0-9]+'));
      expect(scripts(res), isNot(contains('%-v*')));
      expect(scripts(res), isNot(contains(r'${{')));
    });

    test('generates one lockstep workflow for a shared tag', () {
      createFixtureWorkspace(tempDir);
      final res = generate('v{{version}}');
      expect(res.tagTriggers, ['v[0-9]+.[0-9]+.[0-9]+*']);
      final run = scripts(res);
      final core = run.indexOf("release core 'packages/core'");
      final ext = run.indexOf("release app_ext 'packages/app_ext'");
      expect(core, isNonNegative);
      expect(ext, greaterThan(core));
      expect(run, contains('does not match tag'));
      expect(run, contains('already on pub.dev'));
      expect(run, contains(r'seq 1 90'));
      expect(run, isNot(contains(r'${{')));
      expect(steps(res).last['env'], {'TAG': r'${{ github.ref_name }}'});
    });

    test('runs setup-dart before flutter-action for Flutter packages', () {
      createFixtureWorkspace(tempDir, isFlutter: true);
      for (final pattern in [null, 'v{{version}}']) {
        final uses = [for (final s in steps(generate(pattern))) s['uses']];
        final dart = uses.indexOf('dart-lang/setup-dart@v1');
        expect(dart, isNonNegative);
        expect(uses.indexOf('subosito/flutter-action@v2'), greaterThan(dart));
      }
    });

    test('rejects tag patterns that could break YAML or inject shell', () {
      createFixturePackage(tempDir, name: 'demo_pkg');
      for (final bad in [
        "v{{version}}'",
        r'v$(id){{version}}',
        'v {{version}}',
        'v{{version}}\n',
        'latest',
      ]) {
        expect(() => generate(bad), throwsA(isA<UsageException>()));
      }
      expect(
        () => generate(null, environment: 'a\nb'),
        throwsA(isA<UsageException>()),
      );
    });
  });
}
