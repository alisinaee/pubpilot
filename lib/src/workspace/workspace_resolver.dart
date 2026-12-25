import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:yaml/yaml.dart';

import '../core/config.dart';
import '../core/exceptions.dart';
import 'models.dart';

/// Resolves single-package repositories, Dart pub workspaces, and Melos
/// monorepos into a deterministic dependency DAG and publish wave plan.
class WorkspaceResolver {
  const WorkspaceResolver();

  /// Resolves the workspace rooted at [rootPath] (normalized to an absolute path).
  WorkspaceInfo resolve(String rootPath, {PubpilotConfig? config}) {
    final absRoot = p.normalize(Directory(rootPath).absolute.path);
    final rootDir = Directory(absRoot);
    if (!rootDir.existsSync()) {
      throw NotFoundException('Directory does not exist: $absRoot');
    }

    final cfg = config ?? PubpilotConfig.load(absRoot);
    final rootPubspecFile = File(p.join(absRoot, 'pubspec.yaml'));
    final melosFile = File(p.join(absRoot, 'melos.yaml'));

    final rootPubspec =
        rootPubspecFile.existsSync() ? _readYamlMap(rootPubspecFile) : null;
    final melosYaml = melosFile.existsSync() ? _readYamlMap(melosFile) : null;

    WorkspaceKind kind;
    final packageDirs = <String>[];

    final workspaceEntries = _stringList(rootPubspec?['workspace']);
    final melosRootSection =
        rootPubspec?['melos'] is Map<Object?, Object?>
            ? rootPubspec!['melos']! as Map<Object?, Object?>
            : null;
    final melosGlobs = _stringList(
      melosYaml?['packages'] ?? melosRootSection?['packages'],
    );

    if (workspaceEntries.isNotEmpty) {
      kind = WorkspaceKind.pubWorkspace;
      for (final entry in workspaceEntries) {
        packageDirs.addAll(_expandPattern(absRoot, entry));
      }
      // Also include root itself if it has a real publishable package (not just workspace root).
      if (rootPubspec != null &&
          rootPubspec['name'] is String &&
          rootPubspec['publish_to'] != 'none' &&
          rootPubspec['version'] != null) {
        packageDirs.add(absRoot);
      }
    } else if (melosGlobs.isNotEmpty) {
      kind = WorkspaceKind.melos;
      for (final pattern in melosGlobs) {
        if (pattern.startsWith('!')) continue;
        packageDirs.addAll(_expandPattern(absRoot, pattern));
      }
      final excluded = <String>{};
      for (final pattern in melosGlobs) {
        if (!pattern.startsWith('!')) continue;
        excluded.addAll(_expandPattern(absRoot, pattern.substring(1)));
      }
      packageDirs.removeWhere(excluded.contains);
    } else if (rootPubspec != null && rootPubspec['name'] is String) {
      kind = WorkspaceKind.single;
      packageDirs.add(absRoot);
    } else {
      throw NotFoundException(
        'No pubspec.yaml or melos.yaml found in $absRoot.',
      );
    }

    final uniqueDirs = packageDirs.map(p.normalize).toSet().toList()..sort();
    final rawPackages = <_RawPackage>[];
    for (final dirPath in uniqueDirs) {
      final pubspecFile = File(p.join(dirPath, 'pubspec.yaml'));
      if (!pubspecFile.existsSync()) continue;
      final yaml = _readYamlMap(pubspecFile);
      if (yaml == null || yaml['name'] is! String) continue;
      rawPackages.add(_parseRawPackage(absRoot, dirPath, yaml, cfg));
    }

    if (rawPackages.isEmpty) {
      throw NotFoundException(
        'Workspace at $absRoot contains no valid Dart packages.',
      );
    }

    final publishableNames = {
      for (final r in rawPackages)
        if (r.isPublishable) r.name,
    };

    final packages = <PackageInfo>[];
    for (final r in rawPackages) {
      final internalDeps =
          r.dependencies.keys
              .where((dep) => dep != r.name && publishableNames.contains(dep))
              .toList()
            ..sort();
      packages.add(r.toPackageInfo(internalDeps));
    }
    packages.sort((a, b) => a.name.compareTo(b.name));

    final publishable = packages.where((pkg) => pkg.isPublishable).toList();
    final byName = {for (final pkg in publishable) pkg.name: pkg};

    final issues = _checkConstraints(publishable, byName);
    final (waves, hasCycle) = _topologicalWaves(publishable);
    if (hasCycle) {
      final inWaves = {for (final w in waves) ...w};
      final cyclic =
          publishable
              .where((pkg) => !inWaves.contains(pkg.name))
              .map((pkg) => pkg.name)
              .toList()
            ..sort();
      for (final name in cyclic) {
        issues.add(
          DependencyIssue(
            packageName: name,
            dependencyName: name,
            severity: 'error',
            message:
                'Package "$name" is part of a circular internal dependency '
                'cycle (${cyclic.join(', ')}).',
          ),
        );
      }
    }

    final slug = _detectGitHubSlug(absRoot, packages);

    return WorkspaceInfo(
      rootPath: absRoot,
      kind: kind,
      packages: packages,
      publishablePackages: publishable,
      publishWaves: waves,
      dependencyIssues: issues,
      hasCycle: hasCycle,
      gitRemoteSlug: slug,
    );
  }

  /// Resolves a single target package from [workspace], or throws
  /// [NotFoundException] / [UsageException] when missing or ambiguous.
  PackageInfo selectSinglePackage(
    WorkspaceInfo workspace, {
    String? packageName,
  }) {
    if (packageName != null && packageName.trim().isNotEmpty) {
      final trimmed = packageName.trim();
      final exact = workspace.findPackage(trimmed);
      if (exact == null) {
        final available = workspace.packages.map((pkg) => pkg.name).join(', ');
        throw NotFoundException(
          'Package "$trimmed" not found in workspace. Available: $available',
        );
      }
      return exact;
    }
    if (workspace.publishablePackages.length == 1) {
      return workspace.publishablePackages.first;
    }
    if (workspace.packages.length == 1) {
      return workspace.packages.first;
    }
    final names = workspace.publishablePackages
        .map((pkg) => pkg.name)
        .join(', ');
    throw UsageException(
      'Workspace contains multiple packages ($names). Specify a package name '
      'or pass --all.',
    );
  }

  /// Selects all target packages: either [packageName] alone or every
  /// publishable package in wave order.
  List<PackageInfo> selectPackages(
    WorkspaceInfo workspace, {
    String? packageName,
  }) {
    if (packageName != null && packageName.trim().isNotEmpty) {
      return [selectSinglePackage(workspace, packageName: packageName)];
    }
    final byName = {
      for (final pkg in workspace.publishablePackages) pkg.name: pkg,
    };
    final ordered = <PackageInfo>[
      for (final name in workspace.publishOrder)
        if (byName[name] != null) byName[name]!,
    ];
    if (ordered.isNotEmpty) return ordered;
    return workspace.packages;
  }

  List<DependencyIssue> _checkConstraints(
    List<PackageInfo> publishable,
    Map<String, PackageInfo> byName,
  ) {
    final issues = <DependencyIssue>[];
    for (final pkg in publishable) {
      for (final depName in pkg.internalDependencies) {
        final target = byName[depName];
        if (target == null) continue;
        final rawConstraint = pkg.dependencies[depName] ?? '';
        if (rawConstraint == 'path' || rawConstraint == 'git') {
          issues.add(
            DependencyIssue(
              packageName: pkg.name,
              dependencyName: depName,
              severity: 'error',
              message:
                  '${pkg.name} depends on $depName via "$rawConstraint"; '
                  'pub.dev rejects published packages with path/git dependencies.',
            ),
          );
          continue;
        }
        if (target.version == null) continue;
        try {
          final targetVersion = Version.parse(target.version!);
          final constraint = VersionConstraint.parse(rawConstraint);
          if (!constraint.allows(targetVersion)) {
            issues.add(
              DependencyIssue(
                packageName: pkg.name,
                dependencyName: depName,
                severity: 'error',
                message:
                    '${pkg.name} requires $depName $rawConstraint, which does '
                    'not allow sibling version ${target.version}.',
              ),
            );
          }
        } on FormatException {
          issues.add(
            DependencyIssue(
              packageName: pkg.name,
              dependencyName: depName,
              severity: 'warning',
              message:
                  '${pkg.name} has non-standard constraint "$rawConstraint" '
                  'for sibling $depName.',
            ),
          );
        }
      }
    }
    return issues;
  }

  (List<List<String>>, bool) _topologicalWaves(List<PackageInfo> publishable) {
    final inDegree = <String, int>{};
    final dependents = <String, List<String>>{};

    for (final pkg in publishable) {
      inDegree[pkg.name] = pkg.internalDependencies.length;
      dependents.putIfAbsent(pkg.name, () => []);
    }
    for (final pkg in publishable) {
      for (final dep in pkg.internalDependencies) {
        dependents.putIfAbsent(dep, () => []).add(pkg.name);
      }
    }

    final waves = <List<String>>[];
    var remaining = publishable.length;

    while (remaining > 0) {
      final ready =
          inDegree.entries.where((e) => e.value == 0).map((e) => e.key).toList()
            ..sort();
      if (ready.isEmpty) {
        return (waves, true);
      }
      waves.add(ready);
      for (final name in ready) {
        inDegree.remove(name);
        remaining--;
        for (final depOf in dependents[name] ?? const <String>[]) {
          if (inDegree.containsKey(depOf)) {
            inDegree[depOf] = inDegree[depOf]! - 1;
          }
        }
      }
    }

    return (waves, false);
  }

  List<String> _expandPattern(String rootPath, String pattern) {
    final cleaned = pattern
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'/+$'), '');
    if (!cleaned.contains('*')) {
      final dir = Directory(p.normalize(p.join(rootPath, cleaned)));
      return dir.existsSync() ? [dir.path] : const [];
    }

    // Support common glob forms: `packages/*`, `packages/**`, `apps/*/pkg`.
    final segments = cleaned.split('/');
    var candidates = <Directory>[Directory(rootPath)];
    for (final seg in segments) {
      final next = <Directory>[];
      if (seg == '**') {
        for (final dir in candidates) {
          next.add(dir);
          next.addAll(_listSubdirsRecursive(dir));
        }
      } else if (seg.contains('*')) {
        final regex = RegExp(
          '^${RegExp.escape(seg).replaceAll(r'\*', '.*')}\$',
        );
        for (final dir in candidates) {
          if (!dir.existsSync()) continue;
          for (final entity in dir.listSync(followLinks: false)) {
            if (entity is Directory) {
              final base = p.basename(entity.path);
              if (base.startsWith('.') || base == 'build') continue;
              if (regex.hasMatch(base)) next.add(entity);
            }
          }
        }
      } else {
        for (final dir in candidates) {
          final child = Directory(p.join(dir.path, seg));
          if (child.existsSync()) next.add(child);
        }
      }
      candidates = next;
    }

    return candidates
        .where((d) => File(p.join(d.path, 'pubspec.yaml')).existsSync())
        .map((d) => p.normalize(d.path))
        .toList();
  }

  List<Directory> _listSubdirsRecursive(Directory root) {
    final out = <Directory>[];
    if (!root.existsSync()) return out;
    void walk(Directory dir, int depth) {
      if (depth > 5) return;
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! Directory) continue;
        final base = p.basename(entity.path);
        if (base.startsWith('.') ||
            base == 'build' ||
            base == 'node_modules' ||
            base == '.dart_tool') {
          continue;
        }
        out.add(entity);
        walk(entity, depth + 1);
      }
    }

    walk(root, 0);
    return out;
  }

  _RawPackage _parseRawPackage(
    String rootPath,
    String dirPath,
    Map<Object?, Object?> yaml,
    PubpilotConfig cfg,
  ) {
    final name = (yaml['name']! as String).trim();
    final version = yaml['version']?.toString().trim();
    final publishTo = yaml['publish_to']?.toString().trim();
    final isIgnored = cfg.ignorePackages.contains(name);
    final isPublishable =
        !isIgnored &&
        publishTo != 'none' &&
        version != null &&
        version.isNotEmpty;

    final deps = _parseDeps(yaml['dependencies']);
    final devDeps = _parseDeps(yaml['dev_dependencies']);
    final isFlutter =
        deps['flutter'] == 'sdk' ||
        deps.containsKey('flutter') ||
        (yaml['flutter'] != null);

    final envMap =
        yaml['environment'] is Map<Object?, Object?>
            ? yaml['environment']! as Map<Object?, Object?>
            : null;
    final platformsMap =
        yaml['platforms'] is Map<Object?, Object?>
            ? yaml['platforms']! as Map<Object?, Object?>
            : null;
    final flutterSection =
        yaml['flutter'] is Map<Object?, Object?>
            ? yaml['flutter']! as Map<Object?, Object?>
            : null;
    final pluginSection =
        flutterSection?['plugin'] is Map<Object?, Object?>
            ? flutterSection!['plugin']! as Map<Object?, Object?>
            : null;
    final pluginPlatformsMap =
        pluginSection?['platforms'] is Map<Object?, Object?>
            ? pluginSection!['platforms']! as Map<Object?, Object?>
            : null;
    final screenshotPaths = <String>[];
    if (yaml['screenshots'] is List) {
      for (final item in yaml['screenshots']! as List) {
        if (item is Map<Object?, Object?> && item['path'] is String) {
          final pathVal = (item['path']! as String).trim();
          if (pathVal.isNotEmpty) screenshotPaths.add(pathVal);
        }
      }
    }

    final rel = p.relative(dirPath, from: rootPath);

    return _RawPackage(
      name: name,
      path: dirPath,
      relativePath: rel == '.' ? '.' : rel.replaceAll('\\', '/'),
      version: version,
      publishTo: publishTo,
      isPublishable: isPublishable,
      isFlutter: isFlutter,
      isFlutterPlugin: pluginSection != null,
      pluginPlatforms:
          pluginPlatformsMap?.keys.map((k) => k.toString()).toList() ??
          const [],
      description: yaml['description']?.toString().trim(),
      homepage: yaml['homepage']?.toString().trim(),
      repository: yaml['repository']?.toString().trim(),
      issueTracker: yaml['issue_tracker']?.toString().trim(),
      documentation: yaml['documentation']?.toString().trim(),
      sdkConstraint: envMap?['sdk']?.toString().trim(),
      topics: _stringList(yaml['topics']),
      platforms:
          platformsMap?.keys.map((k) => k.toString()).toList() ?? const [],
      funding: _stringList(yaml['funding']),
      screenshots: screenshotPaths,
      dependencies: deps,
      devDependencies: devDeps,
      hasReadme: _hasAnyFile(dirPath, const [
        'README.md',
        'readme.md',
        'README',
      ]),
      hasChangelog: _hasAnyFile(dirPath, const [
        'CHANGELOG.md',
        'changelog.md',
      ]),
      hasLicense: _hasAnyFile(dirPath, const [
        'LICENSE',
        'LICENSE.md',
        'LICENSE.txt',
      ]),
      hasExample: Directory(p.join(dirPath, 'example')).existsSync(),
    );
  }

  static Map<String, String> _parseDeps(Object? raw) {
    if (raw is! Map<Object?, Object?>) return const {};
    final out = <String, String>{};
    for (final entry in raw.entries) {
      final key = entry.key?.toString().trim();
      if (key == null || key.isEmpty) continue;
      final val = entry.value;
      if (val == null) {
        out[key] = 'any';
      } else if (val is String) {
        out[key] = val.trim();
      } else if (val is Map<Object?, Object?>) {
        if (val.containsKey('sdk')) {
          out[key] = 'sdk';
        } else if (val.containsKey('path')) {
          out[key] = 'path';
        } else if (val.containsKey('git')) {
          out[key] = 'git';
        } else if (val['version'] != null) {
          out[key] = val['version'].toString().trim();
        } else {
          out[key] = 'hosted';
        }
      }
    }
    return out;
  }

  static bool _hasAnyFile(String dirPath, List<String> names) {
    for (final name in names) {
      if (File(p.join(dirPath, name)).existsSync()) return true;
    }
    return false;
  }

  static List<String> _stringList(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
  }

  static Map<Object?, Object?>? _readYamlMap(File file) {
    try {
      final doc = loadYaml(file.readAsStringSync());
      return doc is Map<Object?, Object?> ? doc : null;
    } on Exception {
      return null;
    }
  }

  static String? _detectGitHubSlug(
    String rootPath,
    List<PackageInfo> packages,
  ) {
    // 1. Check .git/config directly (fast, zero subprocess overhead).
    final gitConfig = File(p.join(rootPath, '.git', 'config'));
    if (gitConfig.existsSync()) {
      try {
        final content = gitConfig.readAsStringSync();
        final slug = extractGitHubSlug(content);
        if (slug != null) return slug;
      } on Exception {
        // Ignore unreadable git config.
      }
    }
    // 2. Fallback to repository/homepage URL in pubspec.yaml.
    for (final pkg in packages) {
      for (final candidate in [pkg.repository, pkg.homepage]) {
        if (candidate == null) continue;
        final slug = extractGitHubSlug(candidate);
        if (slug != null) return slug;
      }
    }
    return null;
  }

  /// Extracts `owner/repo` from HTTPS or SSH GitHub URLs.
  static String? extractGitHubSlug(String text) {
    final patterns = [
      RegExp(
        r'github\.com[:/]([A-Za-z0-9_.\-]+)/([A-Za-z0-9_.\-]+?)(?:\.git|/|\s|$)',
      ),
    ];
    for (final regex in patterns) {
      final m = regex.firstMatch(text);
      if (m != null) {
        final owner = m.group(1)!;
        var repo = m.group(2)!;
        if (repo.endsWith('.git')) {
          repo = repo.substring(0, repo.length - 4);
        }
        return '$owner/$repo';
      }
    }
    return null;
  }
}

class _RawPackage {
  const _RawPackage({
    required this.name,
    required this.path,
    required this.relativePath,
    required this.version,
    required this.publishTo,
    required this.isPublishable,
    required this.isFlutter,
    required this.isFlutterPlugin,
    required this.pluginPlatforms,
    required this.description,
    required this.homepage,
    required this.repository,
    required this.issueTracker,
    required this.documentation,
    required this.sdkConstraint,
    required this.topics,
    required this.platforms,
    required this.funding,
    required this.screenshots,
    required this.dependencies,
    required this.devDependencies,
    required this.hasReadme,
    required this.hasChangelog,
    required this.hasLicense,
    required this.hasExample,
  });

  final String name;
  final String path;
  final String relativePath;
  final String? version;
  final String? publishTo;
  final bool isPublishable;
  final bool isFlutter;
  final bool isFlutterPlugin;
  final List<String> pluginPlatforms;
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
  final Map<String, String> dependencies;
  final Map<String, String> devDependencies;
  final bool hasReadme;
  final bool hasChangelog;
  final bool hasLicense;
  final bool hasExample;

  PackageInfo toPackageInfo(List<String> internalDeps) => PackageInfo(
    name: name,
    path: path,
    relativePath: relativePath,
    version: version,
    publishTo: publishTo,
    isPublishable: isPublishable,
    isFlutter: isFlutter,
    isFlutterPlugin: isFlutterPlugin,
    pluginPlatforms: pluginPlatforms,
    description: description,
    homepage: homepage,
    repository: repository,
    issueTracker: issueTracker,
    documentation: documentation,
    sdkConstraint: sdkConstraint,
    topics: topics,
    platforms: platforms,
    funding: funding,
    screenshots: screenshots,
    dependencies: dependencies,
    devDependencies: devDependencies,
    internalDependencies: internalDeps,
    hasReadme: hasReadme,
    hasChangelog: hasChangelog,
    hasLicense: hasLicense,
    hasExample: hasExample,
  );
}
