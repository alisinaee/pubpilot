import '../core/process_runner.dart';
import '../workspace/models.dart';

/// Parsed output of `dart pub publish --dry-run` (or `flutter pub publish --dry-run`).
class DryRunResult {
  const DryRunResult({
    required this.passed,
    required this.exitCode,
    required this.warnings,
    required this.errors,
    required this.includedFiles,
    required this.rawOutput,
    this.totalCompressedBytes,
  });

  final bool passed;
  final int exitCode;
  final List<String> warnings;
  final List<String> errors;
  final List<String> includedFiles;
  final int? totalCompressedBytes;
  final String rawOutput;

  Map<String, Object?> toJson() => {
    'passed': passed,
    'exitCode': exitCode,
    'warningCount': warnings.length,
    'errorCount': errors.length,
    'warnings': warnings,
    'errors': errors,
    'includedFileCount': includedFiles.length,
    'includedFiles': includedFiles,
    if (totalCompressedBytes != null)
      'totalCompressedBytes': totalCompressedBytes,
  };
}

/// Runs and parses `dart pub publish --dry-run`.
class DryRunParser {
  const DryRunParser({this.processRunner = const SystemProcessRunner()});

  final ProcessRunner processRunner;

  Future<DryRunResult> run(PackageInfo package) async {
    final exe = package.isFlutter ? 'flutter' : 'dart';
    final res = await processRunner.run(
      exe,
      const ['pub', 'publish', '--dry-run'],
      workingDirectory: package.path,
      timeout: const Duration(minutes: 3),
    );
    return parse(res.combinedOutput, exitCode: res.exitCode);
  }

  /// Parses raw `pub publish --dry-run` output into structured warnings,
  /// errors, included files, and compressed archive size.
  static DryRunResult parse(String output, {required int exitCode}) {
    final warnings = <String>[];
    final errors = <String>[];
    final includedFiles = <String>[];
    int? totalBytes;

    final lines = output.split(RegExp(r'\r?\n'));
    var section = ''; // '', 'tree', 'warnings', 'errors'
    final treeStack = <String>[];

    final sizeRegex = RegExp(
      r'Total compressed archive size:\s*([\d.]+)\s*(B|KB|MB|GB)\b',
      caseSensitive: false,
    );
    final warningSummaryRegex = RegExp(
      r'Package has (\d+) warning',
      caseSensitive: false,
    );

    for (final rawLine in lines) {
      final line = rawLine.trimRight();
      final trimmed = line.trim();

      final sizeMatch = sizeRegex.firstMatch(trimmed);
      if (sizeMatch != null) {
        final numVal = double.tryParse(sizeMatch.group(1)!);
        final unit = sizeMatch.group(2)!.toUpperCase();
        if (numVal != null) {
          final factor = switch (unit) {
            'KB' => 1024,
            'MB' => 1024 * 1024,
            'GB' => 1024 * 1024 * 1024,
            _ => 1,
          };
          totalBytes = (numVal * factor).round();
        }
        section = '';
        continue;
      }

      if (trimmed.startsWith('Publishing ')) {
        section = 'tree';
        treeStack.clear();
        continue;
      }

      if (trimmed.startsWith('Package validation found the following error') ||
          trimmed.startsWith(
            'Package validation found the following potential issue',
          ) ||
          trimmed.contains('following errors:')) {
        if (trimmed.toLowerCase().contains('error')) {
          section = 'errors';
        } else {
          section = 'warnings';
        }
        continue;
      }

      if (trimmed.startsWith('Package validation found the following hint') ||
          trimmed.startsWith(
            'Package validation found the following warning',
          )) {
        section = 'warnings';
        continue;
      }

      if (trimmed.startsWith('Package has 0 warnings')) {
        section = '';
        continue;
      }

      if (warningSummaryRegex.hasMatch(trimmed)) {
        section = '';
        continue;
      }

      if (section == 'tree') {
        final treeMatch = RegExp(r'^([│├└─\s]+)(.+)$').firstMatch(line);
        if (treeMatch != null) {
          final prefix = treeMatch.group(1)!;
          final nameRaw = treeMatch.group(2)!.trim();
          final sizeSuffix = RegExp(r'\s+\([^)]*B\)$');
          final hasFileSize = sizeSuffix.hasMatch(nameRaw);
          final cleanName = nameRaw.replaceFirst(sizeSuffix, '').trim();
          final depth = (prefix.length ~/ 4) - 1;
          final clampedDepth = depth < 0 ? 0 : depth;
          while (treeStack.length > clampedDepth) {
            treeStack.removeLast();
          }
          if (cleanName.endsWith('/')) {
            treeStack.add(cleanName.substring(0, cleanName.length - 1));
          } else if (!hasFileSize && cleanName.isNotEmpty) {
            // Dart 3.12+ prints directory nodes without a trailing '/' or byte size.
            treeStack.add(cleanName);
          } else if (cleanName.isNotEmpty) {
            final fullPath =
                treeStack.isEmpty
                    ? cleanName
                    : '${treeStack.join('/')}/$cleanName';
            includedFiles.add(fullPath);
          }
          continue;
        }
      }

      if (section == 'errors' && trimmed.startsWith('*')) {
        errors.add(trimmed.substring(1).trim());
        continue;
      }
      if (section == 'warnings' && trimmed.startsWith('*')) {
        warnings.add(trimmed.substring(1).trim());
        continue;
      }

      // Catch fatal lines printed outside bullet lists.
      if (exitCode != 0 &&
          (trimmed.startsWith('Error:') ||
              trimmed.startsWith('Sorry, your package is missing'))) {
        errors.add(trimmed);
      }
    }

    // Dart pub exits with 65 when only warnings (0 fatal errors) are reported.
    final warningOnlyExit =
        exitCode == 65 && warnings.isNotEmpty && errors.isEmpty;
    final passed = errors.isEmpty && (exitCode == 0 || warningOnlyExit);
    return DryRunResult(
      passed: passed,
      exitCode: exitCode,
      warnings: warnings,
      errors: errors,
      includedFiles: includedFiles,
      totalCompressedBytes: totalBytes,
      rawOutput: output,
    );
  }
}
