/// Detected repository workspace layout.
enum WorkspaceKind {
  /// A single standalone Dart/Flutter package at the repository root.
  single,

  /// A Dart 3.5+ pub workspace (`workspace:` list in root `pubspec.yaml`).
  pubWorkspace,

  /// A Melos monorepo (`melos.yaml` or `melos:` in root `pubspec.yaml`).
  melos,
}

/// Metadata parsed from a package's `pubspec.yaml` and directory layout.
class PackageInfo {
  const PackageInfo({
    required this.name,
    required this.path,
    required this.relativePath,
    required this.version,
    required this.isPublishable,
    required this.isFlutter,
    required this.dependencies,
    required this.devDependencies,
    required this.internalDependencies,
    required this.hasReadme,
    required this.hasChangelog,
    required this.hasLicense,
    required this.hasExample,
    this.publishTo,
    this.description,
    this.homepage,
    this.repository,
    this.issueTracker,
    this.documentation,
    this.sdkConstraint,
    this.topics = const [],
    this.platforms = const [],
    this.funding = const [],
    this.screenshots = const [],
    this.isFlutterPlugin = false,
    this.pluginPlatforms = const [],
  });

  final String name;
  final String path;
  final String relativePath;
  final String? version;
  final String? publishTo;
  final bool isPublishable;
  final bool isFlutter;
  final bool isFlutterPlugin;
  final String? description;
  final String? homepage;
  final String? repository;
  final String? issueTracker;
  final String? documentation;
  final String? sdkConstraint;
  final List<String> topics;
  final List<String> platforms;
  final List<String> funding;
  final List<String> screenshots;
  final List<String> pluginPlatforms;

  /// Map of dependency package name -> raw constraint string (or `'path'`/`'sdk'`).
  final Map<String, String> dependencies;
  final Map<String, String> devDependencies;

  /// Names of publishable sibling packages in the same workspace that this
  /// package depends on (regular dependencies).
  final List<String> internalDependencies;

  final bool hasReadme;
  final bool hasChangelog;
  final bool hasLicense;
  final bool hasExample;

  Map<String, Object?> toJson() => {
    'name': name,
    'path': path,
    'relativePath': relativePath,
    'version': version,
    'publishTo': publishTo,
    'isPublishable': isPublishable,
    'isFlutter': isFlutter,
    'description': description,
    'repository': repository,
    'homepage': homepage,
    'issueTracker': issueTracker,
    'documentation': documentation,
    'sdkConstraint': sdkConstraint,
    'topics': topics,
    'platforms': platforms,
    if (funding.isNotEmpty) 'funding': funding,
    if (screenshots.isNotEmpty) 'screenshots': screenshots,
    if (isFlutterPlugin) 'isFlutterPlugin': true,
    if (pluginPlatforms.isNotEmpty) 'pluginPlatforms': pluginPlatforms,
    'internalDependencies': internalDependencies,
    'files': {
      'readme': hasReadme,
      'changelog': hasChangelog,
      'license': hasLicense,
      'example': hasExample,
    },
  };
}

/// An intra-workspace dependency mismatch or cycle detected before publishing.
class DependencyIssue {
  const DependencyIssue({
    required this.packageName,
    required this.dependencyName,
    required this.severity,
    required this.message,
  });

  final String packageName;
  final String dependencyName;

  /// `'error'` or `'warning'`.
  final String severity;
  final String message;

  Map<String, Object?> toJson() => {
    'package': packageName,
    'dependency': dependencyName,
    'severity': severity,
    'message': message,
  };
}

/// Full resolved workspace structure including publishable waves and issues.
class WorkspaceInfo {
  const WorkspaceInfo({
    required this.rootPath,
    required this.kind,
    required this.packages,
    required this.publishablePackages,
    required this.publishWaves,
    required this.dependencyIssues,
    required this.hasCycle,
    this.gitRemoteSlug,
  });

  final String rootPath;
  final WorkspaceKind kind;
  final List<PackageInfo> packages;
  final List<PackageInfo> publishablePackages;

  /// Ordered waves of publishable package names; wave N depends only on waves < N.
  final List<List<String>> publishWaves;
  final List<DependencyIssue> dependencyIssues;
  final bool hasCycle;

  /// Detected GitHub `owner/repo` slug from `repository:` URL or git remote.
  final String? gitRemoteSlug;

  bool get isMultiPackage => publishablePackages.length > 1;

  /// Finds a package by exact name (publishable or non-publishable).
  PackageInfo? findPackage(String name) {
    for (final pkg in packages) {
      if (pkg.name == name) return pkg;
    }
    return null;
  }

  /// Finds a publishable package by exact name.
  PackageInfo? findPublishable(String name) {
    for (final pkg in publishablePackages) {
      if (pkg.name == name) return pkg;
    }
    return null;
  }

  /// Flattened topological publish order across all waves.
  List<String> get publishOrder => [for (final wave in publishWaves) ...wave];

  Map<String, Object?> toJson() => {
    'rootPath': rootPath,
    'kind': kind.name,
    'isMultiPackage': isMultiPackage,
    'gitRemoteSlug': gitRemoteSlug,
    'totalPackages': packages.length,
    'publishableCount': publishablePackages.length,
    'publishWaves': publishWaves,
    'hasCycle': hasCycle,
    'dependencyIssues': dependencyIssues.map((i) => i.toJson()).toList(),
    'packages': packages.map((pkg) => pkg.toJson()).toList(),
  };
}
