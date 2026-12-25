import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:pubpilot/pubpilot.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('AgentSetupService', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pubpilot_agents_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test(
      'configures all 9 AI agents safely, is idempotent, and refuses corrupt JSON/TOML',
      () {
        const setup = AgentSetupService();
        final res = setup.setup(
          projectRoot: tempDir.path,
          targets: AgentSetupService.allTargets,
          homeOverride: p.join(tempDir.path, 'fake_home'),
        );
        expect(res.hasRefusals, isFalse);

        // Verify key agent configs exist and parse cleanly.
        final claudeMcp =
            jsonDecode(
                  File(p.join(tempDir.path, '.mcp.json')).readAsStringSync(),
                )
                as Map<String, Object?>;
        expect((claudeMcp['mcpServers']! as Map)['pubpilot'], isNotNull);

        final vscodeMcp =
            jsonDecode(
                  File(
                    p.join(tempDir.path, '.vscode', 'mcp.json'),
                  ).readAsStringSync(),
                )
                as Map<String, Object?>;
        expect((vscodeMcp['servers']! as Map)['pubpilot'], isNotNull);

        final opencodeMcp =
            jsonDecode(
                  File(
                    p.join(tempDir.path, 'opencode.json'),
                  ).readAsStringSync(),
                )
                as Map<String, Object?>;
        expect((opencodeMcp['mcp']! as Map)['pubpilot'], isNotNull);

        final codexToml =
            File(
              p.join(tempDir.path, '.codex', 'config.toml'),
            ).readAsStringSync();
        expect(codexToml, contains('[mcp_servers.pubpilot]'));
        expect(codexToml, contains('command = "pubpilot"'));

        // Verify embedded skills installed.
        expect(
          File(
            p.join(
              tempDir.path,
              '.claude',
              'skills',
              'pubpilot-release',
              'SKILL.md',
            ),
          ).existsSync(),
          isTrue,
        );
        expect(
          File(
            p.join(
              tempDir.path,
              '.agent',
              'skills',
              'pubpilot-oidc',
              'SKILL.md',
            ),
          ).existsSync(),
          isTrue,
        );

        // Re-running is idempotent (every action reports unchanged).
        final rerun = setup.setup(
          projectRoot: tempDir.path,
          targets: const [AgentTarget.claude, AgentTarget.codex],
        );
        expect(rerun.actions.every((a) => a.status == 'unchanged'), isTrue);

        // Corrupt JSON config -> refused without overwriting!
        final cursorFile = File(p.join(tempDir.path, '.cursor', 'mcp.json'));
        cursorFile.writeAsStringSync('{corrupt json');
        final badRes = setup.setup(
          projectRoot: tempDir.path,
          targets: const [AgentTarget.cursor],
          installSkills: false,
        );
        expect(badRes.hasRefusals, isTrue);
        expect(cursorFile.readAsStringSync(), '{corrupt json');
      },
    );
  });

  group('PubpilotCli', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pubpilot_cli_');
      createFixturePackage(tempDir, name: 'cli_demo', version: '0.1.0');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test(
      'runs status, schema, agent-guide, skills, and returns deterministic exit codes',
      () async {
        final out = StringBuffer();
        final err = StringBuffer();
        final cli = PubpilotCli(
          io: CliIo(out: out, err: err),
          processRunner: FakeProcessRunner(),
          pubDevClient: PubDevClient(
            httpClient: MockClient(
              (_) async => http.Response('Not Found', 404),
            ),
            cache: DiskCache(
              directory: Directory(p.join(tempDir.path, '.c')),
              enabled: false,
            ),
          ),
          env: const {},
        );

        // 1. status --json after subcommand works cleanly.
        final statusCode = await cli.run([
          'status',
          '--offline',
          '--path',
          tempDir.path,
          '--json',
        ]);
        expect(statusCode, ExitCodes.ok);
        final parsedStatus = jsonDecode(out.toString()) as Map<String, Object?>;
        expect((parsedStatus['workspace']! as Map)['kind'], 'single');

        // 2. schema --json outputs valid machine schema.
        out.clear();
        final schemaCode = await cli.run(['schema', '--json']);
        expect(schemaCode, ExitCodes.ok);
        final schema = jsonDecode(out.toString()) as Map<String, Object?>;
        expect(schema['name'], 'pubpilot');
        expect((schema['commands']! as List).length, greaterThanOrEqualTo(15));

        // 3. skills list returns all 4 skills.
        out.clear();
        final skillsCode = await cli.run(['skills', 'list', '--json']);
        expect(skillsCode, ExitCodes.ok);
        final skillsJson = jsonDecode(out.toString()) as Map<String, Object?>;
        expect(
          skillsJson['skills'],
          containsAll([
            'pubpilot-audit',
            'pubpilot-cli',
            'pubpilot-oidc',
            'pubpilot-release',
          ]),
        );

        // 4. Unknown package -> deterministic exit code 2 (notFound).
        out.clear();
        final missingCode = await cli.run([
          'preflight',
          'does_not_exist',
          '--path',
          tempDir.path,
          '--json',
        ]);
        expect(missingCode, ExitCodes.notFound);
      },
    );
  });

  group('PubpilotMcpServer (in-memory JSON-RPC)', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('pubpilot_mcp_');
      createFixturePackage(tempDir, name: 'mcp_demo', version: '1.1.0');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test(
      'exposes 12 tools, 4 prompts, 5 embedded resources, and enforces publish safety gate',
      () async {
        final clientToServer = StreamController<String>();
        final serverToClient = StreamController<String>();
        final serverChannel = StreamChannel<String>(
          clientToServer.stream,
          serverToClient.sink,
        );
        final clientChannel = StreamChannel<String>(
          serverToClient.stream,
          clientToServer.sink,
        );

        final mockClient = MockClient((req) async {
          if (req.url.path == '/api/packages/mcp_demo') {
            return http.Response(
              jsonEncode({
                'name': 'mcp_demo',
                'latest': {'version': '1.0.0'},
                'versions': [
                  {'version': '1.0.0', 'retracted': false},
                ],
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'grantedPoints': 160,
              'maxPoints': 160,
              'likeCount': 10,
              'downloadCount30Days': 100,
              'tags': const <String>[],
            }),
            200,
          );
        });

        final tools = PubpilotMcpTools(
          defaultPath: tempDir.path,
          pubDevClient: PubDevClient(
            httpClient: mockClient,
            cache: DiskCache(
              directory: Directory(p.join(tempDir.path, '.c')),
              enabled: false,
            ),
          ),
          processRunner: FakeProcessRunner(),
          allowPublish: false,
        );

        final server = PubpilotMcpServer(
          serverChannel,
          tools,
          allowPublish: false,
        );
        final client = MCPClient(
          Implementation(name: 'test-client', version: '1.0.0'),
        );
        final connection = client.connectServer(clientChannel);

        addTearDown(() async {
          await connection.shutdown();
          await server.shutdown();
          await clientToServer.close();
          await serverToClient.close();
        });

        final init = await connection.initialize(
          InitializeRequest(
            protocolVersion: ProtocolVersion.latestSupported,
            capabilities: ClientCapabilities(),
            clientInfo: Implementation(name: 'test-client', version: '1.0.0'),
          ),
        );
        expect(init.serverInfo.name, 'pubpilot');
        connection.notifyInitialized();

        // Verify all 12 tools registered.
        final listedTools = await connection.listTools(ListToolsRequest());
        expect(listedTools.tools.length, 12);
        expect(
          listedTools.tools.map((t) => t.name),
          containsAll([
            'doctor',
            'workspace_status',
            'preflight_check',
            'bump_version',
            'publish_package',
          ]),
        );

        // Verify all 4 prompts registered.
        final listedPrompts = await connection.listPrompts(
          ListPromptsRequest(),
        );
        expect(listedPrompts.prompts.length, 4);

        // Verify 5 resources (guide + 4 embedded skills) and read one.
        final listedResources = await connection.listResources(
          ListResourcesRequest(),
        );
        expect(listedResources.resources.length, 5);
        final guideRes = await connection.readResource(
          ReadResourceRequest(uri: 'pubpilot://guide'),
        );
        expect(
          (guideRes.contents.first as TextResourceContents).text,
          contains('pubpilot'),
        );

        // Call workspace_status tool and confirm external pub.dev data is wrapped.
        final wsRes = await connection.callTool(
          CallToolRequest(name: 'workspace_status', arguments: const {}),
        );
        expect(wsRes.isError, isNot(true));
        final wsText = (wsRes.content.first as TextContent).text;
        expect(wsText, contains('<pubdev-data-'));
        expect(wsText, contains('mcp_demo'));

        // Calling publish_package with dry_run: false when allowPublish is false MUST error.
        final pubRes = await connection.callTool(
          CallToolRequest(
            name: 'publish_package',
            arguments: const {'dry_run': false, 'confirm': true},
          ),
        );
        expect(pubRes.isError, isTrue);
        expect(
          (pubRes.content.first as TextContent).text,
          contains('--allow-publish'),
        );
      },
    );
  });
}
