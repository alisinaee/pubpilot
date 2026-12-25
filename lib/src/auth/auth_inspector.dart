import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/process_runner.dart';

/// Safe metadata snapshot of local `pub-credentials.json` — never holds raw
/// OAuth access or refresh tokens.
class LocalCredentialsStatus {
  const LocalCredentialsStatus({
    required this.path,
    required this.exists,
    required this.validJson,
    required this.hasAccessToken,
    required this.hasRefreshToken,
    required this.isExpired,
    this.expiresAt,
    this.scopes = const [],
  });

  final String path;
  final bool exists;
  final bool validJson;
  final bool hasAccessToken;
  final bool hasRefreshToken;
  final bool isExpired;
  final DateTime? expiresAt;
  final List<String> scopes;

  /// Ready when credentials exist, parse cleanly, and either aren't expired or
  /// have a refresh token that `dart pub` can auto-refresh.
  bool get isUsable =>
      exists &&
      validJson &&
      (hasRefreshToken || (hasAccessToken && !isExpired));

  Map<String, Object?> toJson() => {
    'path': path,
    'exists': exists,
    'validJson': validJson,
    'hasAccessToken': hasAccessToken,
    'hasRefreshToken': hasRefreshToken,
    'isExpired': isExpired,
    'isUsable': isUsable,
    if (expiresAt != null) 'expiresAt': expiresAt!.toUtc().toIso8601String(),
    'scopes': scopes,
  };
}

/// Detected CI / OIDC / Service Account authentication readiness.
class AuthStatusReport {
  const AuthStatusReport({
    required this.localCredentials,
    required this.inGithubActions,
    required this.hasGithubOidcEndpoint,
    required this.hasPubTokenEnv,
    required this.hasGcpCredentialsEnv,
    required this.configuredTokenRepos,
    required this.oidcWorkflowFiles,
    required this.recommendedMode,
    required this.hints,
  });

  final LocalCredentialsStatus localCredentials;
  final bool inGithubActions;
  final bool hasGithubOidcEndpoint;
  final bool hasPubTokenEnv;
  final bool hasGcpCredentialsEnv;
  final List<String> configuredTokenRepos;
  final List<String> oidcWorkflowFiles;
  final String recommendedMode;
  final List<String> hints;

  Map<String, Object?> toJson() => {
    'localCredentials': localCredentials.toJson(),
    'ci': {
      'inGithubActions': inGithubActions,
      'hasGithubOidcEndpoint': hasGithubOidcEndpoint,
      'hasPubTokenEnv': hasPubTokenEnv,
      'hasGcpCredentialsEnv': hasGcpCredentialsEnv,
    },
    'configuredTokenRepos': configuredTokenRepos,
    'oidcWorkflowFiles': oidcWorkflowFiles,
    'recommendedMode': recommendedMode,
    'hints': hints,
  };
}

/// Inspects pub.dev authentication state safely without exposing secrets.
class AuthInspector {
  const AuthInspector({this.processRunner = const SystemProcessRunner()});

  final ProcessRunner processRunner;

  /// Resolves the canonical `pub-credentials.json` path for the current OS.
  static String defaultCredentialsPath({
    Map<String, String>? env,
    bool? isMacOS,
    bool? isWindows,
  }) {
    final environment = env ?? Platform.environment;
    final override = environment['PUBPILOT_CREDENTIALS_PATH']?.trim();
    if (override != null && override.isNotEmpty) {
      return override;
    }

    final win = isWindows ?? Platform.isWindows;
    final mac = isMacOS ?? Platform.isMacOS;
    if (win) {
      final appData =
          environment['APPDATA'] ?? environment['USERPROFILE'] ?? '.';
      return p.join(appData, 'dart', 'pub-credentials.json');
    }
    if (mac) {
      final home = environment['HOME'] ?? '.';
      return p.join(
        home,
        'Library',
        'Application Support',
        'dart',
        'pub-credentials.json',
      );
    }
    final xdg = environment['XDG_CONFIG_HOME'];
    if (xdg != null && xdg.isNotEmpty) {
      return p.join(xdg, 'dart', 'pub-credentials.json');
    }
    final home = environment['HOME'] ?? '.';
    return p.join(home, '.config', 'dart', 'pub-credentials.json');
  }

  /// Inspects credentials file, CI env vars, `dart pub token list`, and repo
  /// GitHub Actions workflows.
  Future<AuthStatusReport> inspect({
    required String workspaceRoot,
    Map<String, String>? env,
    String? credentialsPathOverride,
    DateTime Function()? clock,
  }) async {
    final environment = env ?? Platform.environment;
    final now = (clock ?? DateTime.now)();
    final credPath =
        credentialsPathOverride ?? defaultCredentialsPath(env: environment);

    final localCreds = inspectCredentialsFile(credPath, now: now);

    final inGha = environment['GITHUB_ACTIONS']?.toLowerCase() == 'true';
    final hasOidcUrl =
        (environment['ACTIONS_ID_TOKEN_REQUEST_URL'] ?? '').trim().isNotEmpty;
    final hasPubToken = (environment['PUB_TOKEN'] ?? '').trim().isNotEmpty;
    final hasGcpCreds =
        (environment['GOOGLE_APPLICATION_CREDENTIALS'] ?? '').trim().isNotEmpty;

    final tokenRepos = await _listTokenRepos();
    final workflows = detectOidcWorkflows(workspaceRoot);

    String recommended;
    final hints = <String>[];

    if (inGha && hasOidcUrl) {
      recommended = 'oidc';
    } else if (hasPubToken || hasGcpCreds) {
      recommended = 'service-account';
    } else if (workflows.isNotEmpty) {
      recommended = 'oidc';
    } else if (localCreds.isUsable) {
      recommended = 'local';
    } else {
      recommended = 'login-required';
    }

    if (!localCreds.isUsable) {
      hints.add(
        'No active local pub.dev login found. Run `dart pub login` once '
        '(required for first-time package publishing or local gated releases).',
      );
    }
    if (workflows.isEmpty) {
      hints.add(
        'No GitHub Actions OIDC publish workflow detected. Run '
        '`pubpilot oidc init --write` and enable Automated Publishing on '
        'pub.dev Admin for zero-secret tag-triggered releases.',
      );
    }

    return AuthStatusReport(
      localCredentials: localCreds,
      inGithubActions: inGha,
      hasGithubOidcEndpoint: hasOidcUrl,
      hasPubTokenEnv: hasPubToken,
      hasGcpCredentialsEnv: hasGcpCreds,
      configuredTokenRepos: tokenRepos,
      oidcWorkflowFiles: workflows,
      recommendedMode: recommended,
      hints: hints,
    );
  }

  /// Parses metadata from [credPath] without storing or returning raw secrets.
  LocalCredentialsStatus inspectCredentialsFile(
    String credPath, {
    DateTime? now,
  }) {
    final file = File(credPath);
    if (!file.existsSync()) {
      return LocalCredentialsStatus(
        path: credPath,
        exists: false,
        validJson: false,
        hasAccessToken: false,
        hasRefreshToken: false,
        isExpired: true,
      );
    }

    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, Object?>) {
        return LocalCredentialsStatus(
          path: credPath,
          exists: true,
          validJson: false,
          hasAccessToken: false,
          hasRefreshToken: false,
          isExpired: true,
        );
      }

      final access = decoded['accessToken'];
      final refresh = decoded['refreshToken'];
      final exp = decoded['expiration'];
      final scopesRaw = decoded['scopes'];

      final hasAccess = access is String && access.trim().isNotEmpty;
      final hasRefresh = refresh is String && refresh.trim().isNotEmpty;
      final expiresAt =
          exp is int
              ? DateTime.fromMillisecondsSinceEpoch(exp, isUtc: true)
              : null;
      final current = (now ?? DateTime.now()).toUtc();
      final isExpired = expiresAt == null || !expiresAt.isAfter(current);

      final scopes = <String>[
        if (scopesRaw is List)
          for (final s in scopesRaw)
            if (s is String) s,
      ];

      return LocalCredentialsStatus(
        path: credPath,
        exists: true,
        validJson: true,
        hasAccessToken: hasAccess,
        hasRefreshToken: hasRefresh,
        isExpired: isExpired,
        expiresAt: expiresAt,
        scopes: scopes,
      );
    } on Exception {
      return LocalCredentialsStatus(
        path: credPath,
        exists: true,
        validJson: false,
        hasAccessToken: false,
        hasRefreshToken: false,
        isExpired: true,
      );
    }
  }

  /// Scans `.github/workflows/*.{yml,yaml}` for pub.dev OIDC publishing setup.
  List<String> detectOidcWorkflows(String workspaceRoot) {
    final wfDir = Directory(p.join(workspaceRoot, '.github', 'workflows'));
    if (!wfDir.existsSync()) return const [];
    final matched = <String>[];
    for (final entity in wfDir.listSync(followLinks: false)) {
      if (entity is! File) continue;
      final ext = p.extension(entity.path).toLowerCase();
      if (ext != '.yml' && ext != '.yaml') continue;
      try {
        final content = entity.readAsStringSync();
        final hasIdToken = content.contains('id-token: write');
        final hasPubPublish =
            content.contains('pub publish') ||
            content.contains(
              'dart-lang/setup-dart/.github/workflows/publish.yml',
            );
        if (hasIdToken && hasPubPublish) {
          matched.add(
            p.relative(entity.path, from: workspaceRoot).replaceAll('\\', '/'),
          );
        }
      } on Exception {
        // Skip unreadable files.
      }
    }
    matched.sort();
    return matched;
  }

  Future<List<String>> _listTokenRepos() async {
    final res = await processRunner.run('dart', const [
      'pub',
      'token',
      'list',
    ], timeout: const Duration(seconds: 15));
    if (!res.ok) return const [];
    final repos = <String>[];
    final urlRegex = RegExp(r'https?://[^\s]+');
    for (final line in res.stdout.split('\n')) {
      final m = urlRegex.firstMatch(line);
      if (m != null) {
        repos.add(m.group(0)!);
      }
    }
    return repos;
  }
}
