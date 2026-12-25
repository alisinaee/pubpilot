import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// Optional project-level configuration loaded from `pubpilot.yaml` or a
/// `pubpilot:` section inside the workspace root `pubspec.yaml`.
class PubpilotConfig {
  const PubpilotConfig({
    this.minPanaScore,
    this.requireCleanGit = true,
    this.requireChangelog = true,
    this.tagPattern,
    this.publishMode = 'auto',
    this.githubEnvironment,
    this.ignorePackages = const [],
    this.pubHostedUrl = 'https://pub.dev',
  });

  /// Minimum `pana` / static readiness score (0–160) required to pass preflight.
  final int? minPanaScore;

  /// Whether git working tree must be clean before publishing.
  final bool requireCleanGit;

  /// Whether `CHANGELOG.md` must contain a section matching the package version.
  final bool requireChangelog;

  /// Optional override tag pattern (e.g. `v{{version}}` or `{{name}}-v{{version}}`).
  final String? tagPattern;

  /// Preferred publish mode: `auto`, `oidc`, `local`, or `service-account`.
  final String publishMode;

  /// Optional GitHub Actions environment name for OIDC deployments.
  final String? githubEnvironment;

  /// Package names excluded from workspace release waves.
  final List<String> ignorePackages;

  /// Base URL of the pub repository (defaults to `https://pub.dev`).
  final String pubHostedUrl;

  /// Loads configuration from [rootPath], falling back cleanly to defaults.
  static PubpilotConfig load(String rootPath, {Map<String, String>? env}) {
    final environment = env ?? Platform.environment;
    final hostedEnv = environment['PUB_HOSTED_URL']?.trim();
    final defaultHosted =
        (hostedEnv != null && hostedEnv.isNotEmpty)
            ? hostedEnv
            : 'https://pub.dev';

    Map<Object?, Object?>? raw;
    final dedicated = File(p.join(rootPath, 'pubpilot.yaml'));
    if (dedicated.existsSync()) {
      final parsed = _parseYamlMap(dedicated);
      if (parsed != null) raw = parsed;
    } else {
      final rootPubspec = File(p.join(rootPath, 'pubspec.yaml'));
      if (rootPubspec.existsSync()) {
        final parsed = _parseYamlMap(rootPubspec);
        final section = parsed?['pubpilot'];
        if (section is Map<Object?, Object?>) {
          raw = section;
        }
      }
    }

    if (raw == null) {
      return PubpilotConfig(pubHostedUrl: defaultHosted);
    }

    final ignoreRaw = raw['ignore_packages'];
    final ignore = <String>[
      if (ignoreRaw is List)
        for (final item in ignoreRaw)
          if (item is String && item.trim().isNotEmpty) item.trim(),
    ];

    final minScore = raw['min_pana_score'];
    final mode = raw['publish_mode']?.toString().trim();
    final tagPattern = raw['tag_pattern']?.toString().trim();
    final ghEnv = raw['github_environment']?.toString().trim();
    final hosted = raw['pub_hosted_url']?.toString().trim();

    return PubpilotConfig(
      minPanaScore: minScore is int ? minScore : null,
      requireCleanGit:
          raw['require_clean_git'] is bool
              ? raw['require_clean_git']! as bool
              : true,
      requireChangelog:
          raw['require_changelog'] is bool
              ? raw['require_changelog']! as bool
              : true,
      tagPattern:
          (tagPattern != null && tagPattern.isNotEmpty) ? tagPattern : null,
      publishMode:
          (mode != null &&
                  const {
                    'auto',
                    'oidc',
                    'local',
                    'service-account',
                  }.contains(mode))
              ? mode
              : 'auto',
      githubEnvironment: (ghEnv != null && ghEnv.isNotEmpty) ? ghEnv : null,
      ignorePackages: ignore,
      pubHostedUrl:
          (hosted != null && hosted.isNotEmpty) ? hosted : defaultHosted,
    );
  }

  Map<String, Object?> toJson() => {
    'minPanaScore': minPanaScore,
    'requireCleanGit': requireCleanGit,
    'requireChangelog': requireChangelog,
    'tagPattern': tagPattern,
    'publishMode': publishMode,
    'githubEnvironment': githubEnvironment,
    'ignorePackages': ignorePackages,
    'pubHostedUrl': pubHostedUrl,
  };

  static Map<Object?, Object?>? _parseYamlMap(File file) {
    try {
      final doc = loadYaml(file.readAsStringSync());
      return doc is Map<Object?, Object?> ? doc : null;
    } on Exception {
      return null;
    }
  }
}
