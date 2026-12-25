import 'package:pubpilot/pubpilot.dart';

/// Programmatic example: inspect a Dart workspace and build a wave-ordered
/// pub.dev release plan.
Future<void> main() async {
  const resolver = WorkspaceResolver();
  final workspace = resolver.resolve('.');

  print('Detected ${workspace.kind.name} workspace at ${workspace.rootPath}');
  print('Publishable packages: ${workspace.publishablePackages.length}');
  for (var i = 0; i < workspace.publishWaves.length; i++) {
    print('  Wave ${i + 1}: ${workspace.publishWaves[i].join(', ')}');
  }

  final client = PubDevClient();
  try {
    final planner = ReleasePlanner(
      pubDevClient: client,
      authInspector: const AuthInspector(),
    );
    final plan = await planner.build(workspace, skipLiveLookup: true);
    print('\n${CliRenderer.plan(plan)}');
  } finally {
    client.close();
  }
}
