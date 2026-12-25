import '../auth/auth_inspector.dart';
import '../core/process_runner.dart';
import '../core/version.dart';
import '../workspace/models.dart';
import '../workspace/workspace_resolver.dart';
import 'pana_runner.dart';

/// Diagnostic status of one environment tool or check.
class DoctorCheck {
  const DoctorCheck({
    required this.name,
    required this.ok,
    required this.summary,
    this.hint,
  });

  final String name;
  final bool ok;
  final String summary;
  final String? hint;

  Map<String, Object?> toJson() => {
    'name': name,
    'ok': ok,
    'summary': summary,
    if (hint != null) 'hint': hint,
  };
}

/// Complete environment & workspace readiness diagnostic report.
class DoctorReport {
  const DoctorReport({
    required this.pubpilotVersion,
    required this.ok,
    required this.checks,
    this.workspace,
    this.auth,
  });

  final String pubpilotVersion;
  final bool ok;
  final List<DoctorCheck> checks;
  final WorkspaceInfo? workspace;
  final AuthStatusReport? auth;

  Map<String, Object?> toJson() => {
    'pubpilotVersion': pubpilotVersion,
    'ok': ok,
    'checks': checks.map((c) => c.toJson()).toList(),
    if (workspace != null)
      'workspace': {
        'rootPath': workspace!.rootPath,
        'kind': workspace!.kind.name,
        'publishableCount': workspace!.publishablePackages.length,
        'waves': workspace!.publishWaves,
      },
    if (auth != null) 'auth': auth!.toJson(),
  };
}

/// Inspects local Dart/Flutter/pana/git tools, auth status, and workspace layout.
class DoctorService {
  DoctorService({
    this.processRunner = const SystemProcessRunner(),
    this.workspaceResolver = const WorkspaceResolver(),
    AuthInspector? authInspector,
    PanaRunner? panaRunner,
  }) : _authInspector =
           authInspector ?? AuthInspector(processRunner: processRunner),
       _panaRunner = panaRunner ?? PanaRunner(processRunner: processRunner);

  final ProcessRunner processRunner;
  final WorkspaceResolver workspaceResolver;
  final AuthInspector _authInspector;
  final PanaRunner _panaRunner;

  Future<DoctorReport> run(String rootPath, {Map<String, String>? env}) async {
    final checks = <DoctorCheck>[];

    // Dart SDK
    final dartRes = await processRunner.run('dart', const [
      '--version',
    ], timeout: const Duration(seconds: 10));
    checks.add(
      DoctorCheck(
        name: 'dart',
        ok: dartRes.ok,
        summary:
            dartRes.ok
                ? dartRes.combinedOutput.split('\n').first.trim()
                : 'Dart SDK not found on PATH.',
        hint:
            dartRes.ok ? null : 'Install Dart SDK >= 3.7 from https://dart.dev',
      ),
    );

    // Git
    final gitRes = await processRunner.run('git', const [
      '--version',
    ], timeout: const Duration(seconds: 10));
    checks.add(
      DoctorCheck(
        name: 'git',
        ok: gitRes.ok,
        summary: gitRes.ok ? gitRes.stdout.trim() : 'git not found on PATH.',
        hint:
            gitRes.ok
                ? null
                : 'Install git to enable clean-tree & OIDC tag checks.',
      ),
    );

    // Pana (optional, boosts local scoring accuracy)
    final panaMode = await _panaRunner.detectPanaMode();
    checks.add(
      DoctorCheck(
        name: 'pana',
        ok: panaMode != null,
        summary:
            panaMode != null
                ? 'Installed ($panaMode).'
                : 'Not installed (pubpilot will use its built-in static rubric).',
        hint:
            panaMode == null
                ? 'Optional: run `dart pub global activate pana` for exact pub.dev scoring.'
                : null,
      ),
    );

    // Workspace detection
    WorkspaceInfo? workspace;
    try {
      workspace = workspaceResolver.resolve(rootPath);
      checks.add(
        DoctorCheck(
          name: 'workspace',
          ok: !workspace.hasCycle,
          summary:
              'Detected ${workspace.kind.name} with '
              '${workspace.publishablePackages.length} publishable package(s) '
              'across ${workspace.publishWaves.length} wave(s).',
          hint:
              workspace.hasCycle
                  ? 'Resolve circular internal package dependencies before publishing.'
                  : null,
        ),
      );
    } on Exception catch (e) {
      checks.add(
        DoctorCheck(
          name: 'workspace',
          ok: false,
          summary: 'No Dart workspace found at $rootPath: $e',
          hint:
              'Pass --path <dir> pointing to a Dart package or monorepo root.',
        ),
      );
    }

    // Flutter SDK (only flagged if workspace has a Flutter package)
    final needsFlutter =
        workspace?.publishablePackages.any((pkg) => pkg.isFlutter) ?? false;
    final hasFlutter = await processRunner.hasExecutable('flutter');
    if (needsFlutter || hasFlutter) {
      checks.add(
        DoctorCheck(
          name: 'flutter',
          ok: hasFlutter,
          summary:
              hasFlutter
                  ? 'Flutter SDK available on PATH.'
                  : 'Workspace contains Flutter packages, but `flutter` is not on PATH.',
          hint:
              hasFlutter ? null : 'Install Flutter SDK or activate it in PATH.',
        ),
      );
    }

    // Auth status
    final auth = await _authInspector.inspect(
      workspaceRoot: workspace?.rootPath ?? rootPath,
      env: env,
    );
    final authReady = auth.recommendedMode != 'login-required';
    checks.add(
      DoctorCheck(
        name: 'auth',
        ok: authReady,
        summary:
            'Recommended publish mode: ${auth.recommendedMode} '
            '(local login: ${auth.localCredentials.isUsable ? 'ready' : 'missing'}, '
            'OIDC workflows: ${auth.oidcWorkflowFiles.length}).',
        hint: auth.hints.isNotEmpty ? auth.hints.first : null,
      ),
    );

    final overallOk = checks
        .where((c) => c.name == 'dart' || c.name == 'workspace')
        .every((c) => c.ok);

    return DoctorReport(
      pubpilotVersion: pubpilotVersion,
      ok: overallOk,
      checks: checks,
      workspace: workspace,
      auth: auth,
    );
  }
}
