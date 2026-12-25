import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/exceptions.dart';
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
    this.otherWorkflows = const [],
  });

  final String relativePath;
  final String absolutePath;
  final bool written;
  final bool alreadyExisted;
  final List<String> tagTriggers;
  final String yaml;

  /// Other workflow files that already publish this repository to pub.dev.
  final List<String> otherWorkflows;

  Map<String, Object?> toJson() => {
    'relativePath': relativePath,
    'absolutePath': absolutePath,
    'written': written,
    'alreadyExisted': alreadyExisted,
    'tagTriggers': tagTriggers,
    if (otherWorkflows.isNotEmpty) 'otherWorkflows': otherWorkflows,
    'yaml': yaml,
  };
}

/// Generates official GitHub Actions OIDC (`id-token: write`) workflows for
/// publishing single Dart/Flutter packages or multi-package workspaces.
class OidcWorkflowGenerator {
  const OidcWorkflowGenerator();

  static const _semver = r'[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]*)?';
  static const _versionGlob = '[0-9]+.[0-9]+.[0-9]+*';

  /// Builds `.github/workflows/publish.yml` tailored to [workspace].
  ///
  /// [tagPattern] uses `{{version}}` and `{{name}}`. It defaults to
  /// `{{name}}-v{{version}}` for multi-package workspaces, else `v{{version}}`.
  /// A multi-package pattern without `{{name}}` yields one lockstep workflow.
  ///
  /// When [otherWorkflows] already publish this repository, nothing is written
  /// without [force]: two workflows would compete for the same version.
  OidcWorkflowResult generate(
    WorkspaceInfo workspace, {
    String workflowFileName = 'publish.yml',
    String? tagPattern,
    String? githubEnvironment,
    bool write = false,
    bool force = false,
    List<String> otherWorkflows = const [],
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

    final pattern =
        (tagPattern == null || tagPattern.isEmpty)
            ? (workspace.isMultiPackage
                ? '{{name}}-v{{version}}'
                : 'v{{version}}')
            : tagPattern;
    _checkPattern(pattern);

    final packages =
        workspace.publishablePackages.isNotEmpty
            ? workspace.publishablePackages
            : [workspace.packages.first];
    packages.forEach(_checkPackage);
    final shared = workspace.isMultiPackage && !pattern.contains('{{name}}');

    String trigger(PackageInfo pkg) => pattern
        .replaceAll('{{name}}', pkg.name)
        .replaceAll('{{version}}', _versionGlob);
    final tagTriggers =
        shared
            ? [trigger(packages.first)]
            : [for (final pkg in packages) trigger(pkg)];

    final envLine = _environmentLine(githubEnvironment);
    final yaml =
        shared
            ? _sharedTagWorkflow(
              workspace,
              pattern: pattern,
              hasFlutter: hasFlutter,
              trigger: tagTriggers.single,
              envLine: envLine,
            )
            : workspace.isMultiPackage
            ? _multiPackageWorkflow(
              workspace,
              pattern: pattern,
              hasFlutter: hasFlutter,
              tagTriggers: tagTriggers,
              envLine: envLine,
            )
            : _singlePackageWorkflow(
              packages.first,
              hasFlutter: hasFlutter,
              trigger: tagTriggers.single,
              envLine: envLine,
            );

    final others = otherWorkflows.where((f) => f != relPath).toList();
    var didWrite = false;
    if (write && (force || !exists && others.isEmpty)) {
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
      otherWorkflows: others,
    );
  }

  // Everything interpolated into YAML or bash is restricted to safe characters.
  static void _checkPattern(String pattern) {
    final literals = pattern
        .replaceAll('{{version}}', '')
        .replaceAll('{{name}}', '');
    if ('{{version}}'.allMatches(pattern).length != 1 ||
        !RegExp(r'^[A-Za-z0-9_./-]*$').hasMatch(literals) ||
        pattern.startsWith(RegExp(r'[-./]')) ||
        pattern.contains('..')) {
      throw UsageException(
        'Unsupported tag pattern "$pattern". Use {{version}} exactly once, '
        'optionally {{name}}, and only letters, digits, "_", ".", "/", "-" '
        '(not starting with "-", "." or "/").',
      );
    }
  }

  static void _checkPackage(PackageInfo pkg) {
    if (!RegExp(r'^[A-Za-z0-9_]+$').hasMatch(pkg.name)) {
      throw UsageException('Invalid package name "${pkg.name}".');
    }
    if (!RegExp(r'^[A-Za-z0-9_ ./@+-]+$').hasMatch(_dir(pkg))) {
      throw UsageException(
        'Unsupported characters in package path "${pkg.relativePath}".',
      );
    }
  }

  static String _dir(PackageInfo pkg) => pkg.relativePath.replaceAll('\\', '/');

  static String _yamlDir(PackageInfo pkg) {
    final dir = _dir(pkg);
    return RegExp(r'^[A-Za-z0-9_./-]+$').hasMatch(dir) ? dir : "'$dir'";
  }

  static String _environmentLine(String? environment) {
    if (environment == null || environment.isEmpty) return '';
    if (environment.contains(RegExp(r'[\x00-\x1f]')) ||
        environment.contains(r'${{')) {
      throw const UsageException('Invalid GitHub environment name.');
    }
    final plain =
        RegExp(r'^[A-Za-z][A-Za-z0-9_.-]*$').hasMatch(environment) &&
        !const {'true', 'false', 'null'}.contains(environment.toLowerCase());
    final value =
        plain ? environment : "'${environment.replaceAll("'", "''")}'";
    return '    environment: $value\n';
  }

  /// Bash ERE matching a tag for [pattern]; group 1 is the version.
  static String _tagRegex(String pattern, String name) {
    final literal = pattern
        .replaceAll('{{name}}', name)
        .replaceAll('.', r'\.')
        .replaceAll('{{version}}', '($_semver)');
    return '^$literal\$';
  }

  // setup-dart must run even for Flutter: it configures the pub.dev OIDC token.
  static String _setupSteps(bool hasFlutter) {
    const dart = '''      - name: Set up Dart
        uses: dart-lang/setup-dart@v1''';
    if (!hasFlutter) return dart;
    return '''$dart

      - name: Set up Flutter
        uses: subosito/flutter-action@v2
        with:
          channel: stable''';
  }

  String _singlePackageWorkflow(
    PackageInfo pkg, {
    required bool hasFlutter,
    required String trigger,
    required String envLine,
  }) {
    final tool = hasFlutter ? 'flutter' : 'dart';
    final dirLine =
        pkg.relativePath == '.'
            ? ''
            : '        working-directory: ${_yamlDir(pkg)}\n';

    return '''name: Publish ${pkg.name} to pub.dev

on:
  push:
    tags:
      - '$trigger'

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
        uses: actions/checkout@v7

${_setupSteps(hasFlutter)}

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
    required String pattern,
    required bool hasFlutter,
    required List<String> tagTriggers,
    required String envLine,
  }) {
    final tool = hasFlutter ? 'flutter' : 'dart';
    final tagsYaml = tagTriggers.map((t) => "      - '$t'").join('\n');

    final branches = StringBuffer();
    var keyword = 'if';
    for (final pkg in workspace.publishablePackages) {
      branches
        ..writeln(
          '          $keyword [[ "\$TAG" =~ ${_tagRegex(pattern, pkg.name)} ]]; then',
        )
        ..writeln('            echo "name=${pkg.name}" >> "\$GITHUB_OUTPUT"')
        ..writeln('            echo "dir=${_dir(pkg)}" >> "\$GITHUB_OUTPUT"');
      keyword = 'elif';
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
        uses: actions/checkout@v7

      - name: Resolve tagged package
        id: pkg
        shell: bash
        env:
          TAG: \${{ github.ref_name }}
        run: |
${branches.toString().trimRight()}
          else
            echo "Unknown package tag: \$TAG" >&2; exit 1
          fi

${_setupSteps(hasFlutter)}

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

  String _sharedTagWorkflow(
    WorkspaceInfo workspace, {
    required String pattern,
    required bool hasFlutter,
    required String trigger,
    required String envLine,
  }) {
    final tool = hasFlutter ? 'flutter' : 'dart';
    final byName = {
      for (final pkg in workspace.publishablePackages) pkg.name: pkg,
    };
    final ordered = [
      for (final name in workspace.publishOrder)
        if (byName[name] != null) byName[name]!,
    ];
    // Packages in a dependency cycle have no wave; still list them.
    for (final pkg in workspace.publishablePackages) {
      if (!ordered.contains(pkg)) ordered.add(pkg);
    }
    final calls = [
      for (final pkg in ordered) "          release ${pkg.name} '${_dir(pkg)}'",
    ].join('\n');

    return '''name: Publish workspace packages to pub.dev

on:
  push:
    tags:
      - '$trigger'

permissions:
  contents: read

jobs:
  publish:
    name: Verify & Publish release
    runs-on: ubuntu-latest
$envLine    permissions:
      id-token: write
      contents: read

    steps:
      - name: Checkout repository
        uses: actions/checkout@v7

${_setupSteps(hasFlutter)}

      - name: Install workspace dependencies
        run: $tool pub get

      - name: Verify & publish in dependency order (OIDC)
        shell: bash
        env:
          TAG: \${{ github.ref_name }}
        run: |
          if [[ ! "\$TAG" =~ ${_tagRegex(pattern, '')} ]]; then
            echo "Unexpected release tag: \$TAG" >&2; exit 1
          fi
          VERSION="\${BASH_REMATCH[1]}"
          MATCHED=0

          status() {
            curl -sS -o /dev/null -w '%{http_code}' "https://pub.dev/api/packages/\$1/versions/\$VERSION" || true
          }

          # The token from setup-dart expires while waiting; mint a fresh one.
          refresh_token() {
            PUB_TOKEN="\$(curl -fsS -H "Authorization: bearer \$ACTIONS_ID_TOKEN_REQUEST_TOKEN" "\$ACTIONS_ID_TOKEN_REQUEST_URL&audience=https://pub.dev" | jq -r .value)"
            echo "::add-mask::\$PUB_TOKEN"
            export PUB_TOKEN
          }

          release() {
            local name="\$1" dir="\$2" local_version code
            local_version="\$(sed -n 's/^version:[[:space:]]*//p' "\$dir/pubspec.yaml" | sed 's/#.*//' | tr -d "\\"' \\r")"
            if [[ "\$local_version" != "\$VERSION" ]]; then
              echo "Skipping \$name: version \$local_version does not match tag \$TAG"
              return 0
            fi
            MATCHED=\$((MATCHED + 1))
            code="\$(status "\$name")"
            if [[ "\$code" == 200 ]]; then
              echo "Skipping \$name \$VERSION: already on pub.dev"
              return 0
            fi
            if [[ "\$code" != 404 ]]; then
              echo "Cannot check \$name on pub.dev (HTTP \$code)" >&2; exit 1
            fi
            pushd "\$dir" > /dev/null
            dart format --output=none --set-exit-if-changed .
            $tool analyze --fatal-infos
            if [[ -d test ]]; then $tool test; fi
            refresh_token
            dart pub publish --force
            popd > /dev/null
            for _ in \$(seq 1 90); do
              if [[ "\$(status "\$name")" == 200 ]]; then return 0; fi
              sleep 10
            done
            echo "Timed out waiting for \$name \$VERSION on pub.dev" >&2; exit 1
          }

$calls

          if [[ "\$MATCHED" == 0 ]]; then
            echo "No package has version \$VERSION" >&2; exit 1
          fi
''';
  }
}
