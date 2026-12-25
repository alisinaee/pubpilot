import 'dart:io';

import 'package:path/path.dart' as p;

import '../workspace/models.dart';

/// Generated GitHub Actions OIDC workflow preview or write result.
class OidcWorkflowResult {
  const OidcWorkflowResult({
    required this.relativePath,
    required this.absolutePath,
    required this.written,
    required this.alreadyExisted,
    required this.tagTriggers,
    required this.yaml,
  });

  final String relativePath;
  final String absolutePath;
  final bool written;
  final bool alreadyExisted;
  final List<String> tagTriggers;
  final String yaml;

  Map<String, Object?> toJson() => {
    'relativePath': relativePath,
    'absolutePath': absolutePath,
    'written': written,
    'alreadyExisted': alreadyExisted,
    'tagTriggers': tagTriggers,
    'yaml': yaml,
  };
}

/// Generates official GitHub Actions OIDC (`id-token: write`) workflows for
/// publishing single Dart/Flutter packages or multi-package workspaces.
class OidcWorkflowGenerator {
  const OidcWorkflowGenerator();

  /// Builds `.github/workflows/publish.yml` tailored to [workspace].
  OidcWorkflowResult generate(
    WorkspaceInfo workspace, {
    String workflowFileName = 'publish.yml',
    String? githubEnvironment,
    bool write = false,
    bool force = false,
  }) {
    final hasFlutter = workspace.publishablePackages.any(
      (pkg) => pkg.isFlutter,
    );
    final relPath = '.github/workflows/$workflowFileName';
    final absPath = p.join(
      workspace.rootPath,
      '.github',
      'workflows',
      workflowFileName,
    );
    final file = File(absPath);
    final exists = file.existsSync();

    final tagTriggers =
        workspace.isMultiPackage
            ? [
              for (final pkg in workspace.publishablePackages)
                '${pkg.name}-v[0-9]+.[0-9]+.[0-9]+*',
            ]
            : ['v[0-9]+.[0-9]+.[0-9]+*'];

    final yaml =
        workspace.isMultiPackage
            ? _multiPackageWorkflow(
              workspace,
              hasFlutter: hasFlutter,
              tagTriggers: tagTriggers,
              githubEnvironment: githubEnvironment,
            )
            : _singlePackageWorkflow(
              workspace.publishablePackages.isNotEmpty
                  ? workspace.publishablePackages.first
                  : workspace.packages.first,
              hasFlutter: hasFlutter,
              githubEnvironment: githubEnvironment,
            );

    var didWrite = false;
    if (write && (!exists || force)) {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(yaml);
      didWrite = true;
    }

    return OidcWorkflowResult(
      relativePath: relPath,
      absolutePath: absPath,
      written: didWrite,
      alreadyExisted: exists,
      tagTriggers: tagTriggers,
      yaml: yaml,
    );
  }

  String _singlePackageWorkflow(
    PackageInfo pkg, {
    required bool hasFlutter,
    String? githubEnvironment,
  }) {
    final envLine =
        githubEnvironment != null && githubEnvironment.isNotEmpty
            ? '    environment: $githubEnvironment\n'
            : '';
    final setupStep =
        hasFlutter
            ? '''      - name: Set up Flutter
        uses: subosito/flutter-action@v2
        with:
          channel: stable'''
            : '''      - name: Set up Dart
        uses: dart-lang/setup-dart@v1''';
    final tool = hasFlutter ? 'flutter' : 'dart';
    final dirLine =
        pkg.relativePath == '.'
            ? ''
            : '        working-directory: ${pkg.relativePath}\n';

    return '''name: Publish ${pkg.name} to pub.dev

on:
  push:
    tags:
      - 'v[0-9]+.[0-9]+.[0-9]+*'

permissions:
  contents: read

jobs:
  publish:
    name: Verify & Publish ${pkg.name}
    runs-on: ubuntu-latest
$envLine    permissions:
      id-token: write
      contents: read

    steps:
      - name: Checkout repository
        uses: actions/checkout@v4

$setupStep

      - name: Install dependencies
$dirLine        run: $tool pub get

      - name: Analyze & test
$dirLine        run: |
          dart format --output=none --set-exit-if-changed .
          $tool analyze --fatal-infos
          $tool test

      - name: Publish to pub.dev (OIDC)
$dirLine        run: dart pub publish --force
''';
  }

  String _multiPackageWorkflow(
    WorkspaceInfo workspace, {
    required bool hasFlutter,
    required List<String> tagTriggers,
    String? githubEnvironment,
  }) {
    final envLine =
        githubEnvironment != null && githubEnvironment.isNotEmpty
            ? '    environment: $githubEnvironment\n'
            : '';
    final setupStep =
        hasFlutter
            ? '''      - name: Set up Flutter
        uses: subosito/flutter-action@v2
        with:
          channel: stable'''
            : '''      - name: Set up Dart
        uses: dart-lang/setup-dart@v1''';
    final tool = hasFlutter ? 'flutter' : 'dart';
    final tagsYaml = tagTriggers.map((t) => "      - '$t'").join('\n');

    final caseArms = StringBuffer();
    for (final pkg in workspace.publishablePackages) {
      caseArms.writeln(
        '            ${pkg.name}) echo "dir=${pkg.relativePath}" >> "\$GITHUB_OUTPUT" ;;',
      );
    }

    return '''name: Publish workspace package to pub.dev

on:
  push:
    tags:
$tagsYaml

permissions:
  contents: read

jobs:
  publish:
    name: Verify & Publish tagged package
    runs-on: ubuntu-latest
$envLine    permissions:
      id-token: write
      contents: read

    steps:
      - name: Checkout repository
        uses: actions/checkout@v4

      - name: Resolve tagged package
        id: pkg
        shell: bash
        run: |
          TAG="\${GITHUB_REF_NAME}"
          PKG="\${TAG%-v*}"
          echo "name=\$PKG" >> "\$GITHUB_OUTPUT"
          case "\$PKG" in
${caseArms.toString().trimRight()}
            *) echo "Unknown package tag: \$TAG" >&2; exit 1 ;;
          esac

$setupStep

      - name: Install workspace dependencies
        run: $tool pub get

      - name: Verify package
        working-directory: \${{ steps.pkg.outputs.dir }}
        run: |
          dart format --output=none --set-exit-if-changed .
          $tool analyze --fatal-infos
          $tool test

      - name: Publish to pub.dev (OIDC)
        working-directory: \${{ steps.pkg.outputs.dir }}
        run: dart pub publish --force
''';
  }
}
