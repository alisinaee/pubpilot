import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:yaml_edit/yaml_edit.dart';

import '../core/exceptions.dart';
import '../workspace/models.dart';

/// Planned or applied version bump for a single package.
class PackageBumpItem {
  const PackageBumpItem({
    required this.packageName,
    required this.relativePath,
    required this.previousVersion,
    required this.nextVersion,
    required this.updatedInternalDeps,
    required this.changelogUpdated,
    required this.applied,
  });

  final String packageName;
  final String relativePath;
  final String previousVersion;
  final String nextVersion;
  final Map<String, String> updatedInternalDeps;
  final bool changelogUpdated;
  final bool applied;

  Map<String, Object?> toJson() => {
    'package': packageName,
    'relativePath': relativePath,
    'previousVersion': previousVersion,
    'nextVersion': nextVersion,
    'updatedInternalDeps': updatedInternalDeps,
    'changelogUpdated': changelogUpdated,
    'applied': applied,
  };
}

/// Summary of a workspace or single-package version bump operation.
class BumpResult {
  const BumpResult({
    required this.applied,
    required this.spec,
    required this.items,
  });

  final bool applied;
  final String spec;
  final List<PackageBumpItem> items;

  Map<String, Object?> toJson() => {
    'applied': applied,
    'spec': spec,
    'count': items.length,
    'packages': items.map((i) => i.toJson()).toList(),
  };
}

/// Computes semantic version bumps and updates `pubspec.yaml` losslessly via
/// [YamlEditor] (preserving comments and formatting) along with `CHANGELOG.md`.
class VersionBumper {
  const VersionBumper();

  /// Computes the next semver from [current] given [spec]:
  /// `'patch'`, `'minor'`, `'major'`, `'pre'`, or an explicit semver string.
  static Version computeNextVersion(
    String current,
    String spec, {
    String preId = 'dev',
  }) {
    Version parsed;
    try {
      parsed = Version.parse(current);
    } on FormatException {
      throw UsageException('Current version "$current" is not valid semver.');
    }

    final normalized = spec.trim();
    switch (normalized.toLowerCase()) {
      case 'patch':
        return parsed.nextPatch;
      case 'minor':
        return parsed.nextMinor;
      case 'major':
        return parsed.nextMajor;
      case 'pre':
      case 'prerelease':
        if (parsed.isPreRelease) {
          final pre = parsed.preRelease;
          if (pre.isNotEmpty && pre.last is int) {
            final nextPre = [
              ...pre.sublist(0, pre.length - 1),
              (pre.last as int) + 1,
            ];
            return Version(
              parsed.major,
              parsed.minor,
              parsed.patch,
              pre: nextPre.join('.'),
            );
          }
          return Version(
            parsed.major,
            parsed.minor,
            parsed.patch,
            pre: '${pre.join('.')}.1',
          );
        }
        final nextPatch = parsed.nextPatch;
        return Version(
          nextPatch.major,
          nextPatch.minor,
          nextPatch.patch,
          pre: '$preId.1',
        );
      default:
        try {
          return Version.parse(normalized);
        } on FormatException {
          throw UsageException(
            'Invalid bump spec "$spec". Use patch, minor, major, pre, or an '
            'explicit semver like 1.2.3.',
          );
        }
    }
  }

  /// Previews (`apply: false`) or applies (`apply: true`) version bumps to
  /// [targets], keeping intra-workspace dependency constraints synchronized.
  BumpResult bump({
    required WorkspaceInfo workspace,
    required List<PackageInfo> targets,
    required String spec,
    bool apply = false,
    bool syncInternalDeps = true,
    bool updateChangelog = true,
    String? changelogNote,
    String preId = 'dev',
  }) {
    if (targets.isEmpty) {
      throw const UsageException('No publishable target packages selected.');
    }

    final nextVersions = <String, String>{};
    for (final pkg in targets) {
      if (pkg.version == null || pkg.version!.isEmpty) {
        throw UsageException(
          'Package "${pkg.name}" has no version in pubspec.yaml.',
        );
      }
      final next = computeNextVersion(pkg.version!, spec, preId: preId);
      nextVersions[pkg.name] = next.toString();
    }

    final items = <PackageBumpItem>[];
    final targetNames = {for (final pkg in targets) pkg.name};

    // Update target packages (version + internal deps + changelog).
    for (final pkg in targets) {
      final newVer = nextVersions[pkg.name]!;
      final pubspecFile = File(p.join(pkg.path, 'pubspec.yaml'));
      final originalYaml = pubspecFile.readAsStringSync();
      final editor = YamlEditor(originalYaml);

      editor.update(['version'], newVer);

      final updatedDeps = <String, String>{};
      if (syncInternalDeps) {
        for (final depName in pkg.internalDependencies) {
          final bumpedDep = nextVersions[depName];
          if (bumpedDep != null) {
            final nextConstraint = '^$bumpedDep';
            if (pkg.dependencies[depName] != 'path' &&
                pkg.dependencies[depName] != 'git') {
              editor.update(['dependencies', depName], nextConstraint);
              updatedDeps[depName] = nextConstraint;
            }
          }
        }
      }

      if (apply) {
        pubspecFile.writeAsStringSync(editor.toString());
      }

      var changelogChanged = false;
      if (updateChangelog) {
        final changelogFile = File(p.join(pkg.path, 'CHANGELOG.md'));
        final updatedContent = _buildUpdatedChangelog(
          changelogFile.existsSync() ? changelogFile.readAsStringSync() : null,
          newVer,
          note: changelogNote,
        );
        changelogChanged = updatedContent != null;
        if (apply && updatedContent != null) {
          changelogFile.writeAsStringSync(updatedContent);
        }
      }

      items.add(
        PackageBumpItem(
          packageName: pkg.name,
          relativePath: pkg.relativePath,
          previousVersion: pkg.version!,
          nextVersion: newVer,
          updatedInternalDeps: updatedDeps,
          changelogUpdated: changelogChanged,
          applied: apply,
        ),
      );
    }

    // Also update non-target sibling packages whose dependencies reference bumped packages.
    if (syncInternalDeps) {
      for (final sibling in workspace.publishablePackages) {
        if (targetNames.contains(sibling.name)) continue;
        final toUpdate = <String, String>{};
        for (final depName in sibling.internalDependencies) {
          final bumpedDep = nextVersions[depName];
          if (bumpedDep != null &&
              sibling.dependencies[depName] != 'path' &&
              sibling.dependencies[depName] != 'git') {
            toUpdate[depName] = '^$bumpedDep';
          }
        }
        if (toUpdate.isEmpty) continue;
        if (apply) {
          final file = File(p.join(sibling.path, 'pubspec.yaml'));
          final editor = YamlEditor(file.readAsStringSync());
          for (final entry in toUpdate.entries) {
            editor.update(['dependencies', entry.key], entry.value);
          }
          file.writeAsStringSync(editor.toString());
        }
      }
    }

    return BumpResult(applied: apply, spec: spec, items: items);
  }

  static String? _buildUpdatedChangelog(
    String? existing,
    String newVersion, {
    String? note,
  }) {
    final defaultNote = note ?? '- Release $newVersion.';
    if (existing == null || existing.trim().isEmpty) {
      return '# Changelog\n\n## $newVersion\n\n$defaultNote\n';
    }

    // Already has this exact version heading -> leave untouched.
    final already = RegExp(
      r'^#{1,3}\s+\[?' + RegExp.escape(newVersion) + r'\]?(\s|$|\()',
      multiLine: true,
    );
    if (already.hasMatch(existing)) {
      return null;
    }

    // Promote `## Unreleased` if present.
    final unreleased = RegExp(
      r'^(##\s+)\[?Unreleased\]?[ \t]*(?=\r?$)',
      multiLine: true,
      caseSensitive: false,
    );
    final match = unreleased.firstMatch(existing);
    if (match != null) {
      final headingPrefix = match.group(1)!;
      final after = existing.substring(match.end);
      // `### Added`-style subsections belong to the section; `### 1.0.0` does not.
      final nextHeading = RegExp(
        r'^(?:#{1,2}\s+|###\s+\[?v?\d)',
        multiLine: true,
      ).firstMatch(after);
      final section =
          nextHeading == null ? after : after.substring(0, nextHeading.start);
      final nl = existing.contains('\r\n') ? '\r\n' : '\n';
      final heading =
          '${headingPrefix}Unreleased$nl$nl$headingPrefix$newVersion';
      if (section.trim().isEmpty) {
        return existing.replaceRange(
          match.start,
          match.end,
          '$heading$nl$nl$defaultNote',
        );
      }
      var updated = existing;
      if (note != null) {
        // Keep bullets in one list; separate anything else by a blank line.
        final bullet = RegExp(r'^\s*[-*+]\s');
        final body = section.trimRight();
        final sameList =
            bullet.hasMatch(note) && bullet.hasMatch(body.split('\n').last);
        final end = match.end + body.length;
        updated = existing.replaceRange(
          end,
          end,
          '${sameList ? nl : '$nl$nl'}$note',
        );
      }
      return updated.replaceRange(match.start, match.end, heading);
    }

    // Insert before first `## ` heading, or right after `# Changelog`.
    final firstSection = RegExp(
      r'^##\s+',
      multiLine: true,
    ).firstMatch(existing);
    if (firstSection != null) {
      final before = existing.substring(0, firstSection.start);
      final after = existing.substring(firstSection.start);
      return '$before## $newVersion\n\n$defaultNote\n\n$after';
    }

    return '${existing.trimRight()}\n\n## $newVersion\n\n$defaultNote\n';
  }
}
