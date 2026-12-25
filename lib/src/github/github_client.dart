import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/exceptions.dart';
import '../core/process_runner.dart';
import '../core/redactor.dart';
import '../core/version.dart';

/// GitHub could not be read. [transient] failures are worth retrying.
class GithubException extends PubpilotException {
  const GithubException(super.message, {this.transient = false, super.details});

  final bool transient;
}

/// Read-only GitHub REST client.
///
/// It can only send GET requests, so pubpilot can never approve, cancel or
/// rerun a deployment. Uses the `gh` CLI when it is installed and logged in,
/// else plain HTTPS with `GH_TOKEN` / `GITHUB_TOKEN` when set.
class GithubClient {
  GithubClient({
    this.processRunner = const SystemProcessRunner(),
    http.Client? httpClient,
    Map<String, String>? env,
    this.baseUrl = 'https://api.github.com',
    this.requestTimeout = const Duration(seconds: 20),
  }) : _client = httpClient,
       _env = env ?? Platform.environment;

  final ProcessRunner processRunner;
  final http.Client? _client;
  final Map<String, String> _env;
  final String baseUrl;
  final Duration requestTimeout;

  bool? _useGh;

  String? get _token {
    for (final key in const ['GH_TOKEN', 'GITHUB_TOKEN']) {
      final value = _env[key]?.trim();
      if (value != null && value.isNotEmpty) return value;
    }
    return null;
  }

  /// True when requests are sent without a login (60 requests per hour).
  bool get isAnonymous => _useGh == false && _token == null;

  /// Reads [path] (such as `repos/o/r/actions/runs`). Returns decoded JSON, or
  /// `null` when GitHub answers 404.
  Future<Object?> get(
    String path, {
    Map<String, String> query = const {},
  }) async {
    _useGh ??= await processRunner.hasExecutable('gh');
    if (_useGh!) {
      final viaGh = await _getWithGh(path, query);
      if (viaGh != null) return viaGh.value;
      _useGh = false;
    }
    return _getWithHttp(path, query);
  }

  /// Returns `null` when `gh` is not logged in.
  Future<({Object? value})?> _getWithGh(
    String path,
    Map<String, String> query,
  ) async {
    final ProcessRunResult res;
    try {
      res = await processRunner.run('gh', [
        'api',
        '--method',
        'GET',
        path,
        // Passed as fields: a literal `&` is unsafe in the Windows shell.
        for (final e in query.entries) ...['-f', '${e.key}=${e.value}'],
      ], timeout: requestTimeout);
    } on PubpilotTimeoutException {
      throw const GithubException('GitHub did not answer.', transient: true);
    }
    if (res.ok) return (value: _decode(res.stdout));
    if (res.exitCode == 4 || res.stderr.contains('gh auth login')) return null;
    final status = RegExp(r'\(HTTP (\d{3})\)').firstMatch(res.stderr);
    if (status == null) {
      throw GithubException(
        'Could not reach GitHub: ${Redactor.oneLine(res.stderr)}',
        transient: true,
      );
    }
    return (value: _failOrNull(int.parse(status.group(1)!), res.stderr));
  }

  Future<Object?> _getWithHttp(String path, Map<String, String> query) async {
    final uri = Uri.parse(
      '$baseUrl/$path',
    ).replace(queryParameters: query.isEmpty ? null : query);
    final token = _token;
    final client = _client ?? http.Client();
    try {
      final res = await client
          .get(
            uri,
            headers: {
              'Accept': 'application/vnd.github+json',
              'X-GitHub-Api-Version': '2022-11-28',
              'User-Agent': 'pubpilot/$pubpilotVersion',
              if (token != null) 'Authorization': 'Bearer $token',
            },
          )
          .timeout(requestTimeout);
      if (res.statusCode == 200) return _decode(res.body);
      return _failOrNull(res.statusCode, res.body);
    } on TimeoutException {
      throw const GithubException('GitHub did not answer.', transient: true);
    } on GithubException {
      rethrow;
    } on Exception catch (e) {
      throw GithubException(
        'Could not reach GitHub: ${Redactor.oneLine('$e')}',
        transient: true,
      );
    } finally {
      if (_client == null) client.close();
    }
  }

  static Object? _failOrNull(int status, String body) {
    if (status == 404) return null;
    final rateLimited =
        status == 429 || body.toLowerCase().contains('rate limit');
    throw GithubException(
      rateLimited
          ? 'GitHub rate limit reached. Log in with `gh auth login` to raise it.'
          : 'GitHub answered with HTTP $status.',
      transient: rateLimited || status >= 500,
      details: {'statusCode': status},
    );
  }

  static Object? _decode(String body) {
    try {
      return jsonDecode(body);
    } on FormatException {
      throw const GithubException(
        'GitHub sent an answer that is not JSON.',
        transient: true,
      );
    }
  }
}
