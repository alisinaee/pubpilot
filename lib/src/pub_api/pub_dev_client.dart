import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/disk_cache.dart';
import '../core/exceptions.dart';
import '../core/redactor.dart';
import '../core/version.dart';
import 'models.dart';

/// Typed HTTP client for the pub.dev REST API with TTL disk caching.
class PubDevClient {
  PubDevClient({
    http.Client? httpClient,
    DiskCache? cache,
    String baseUrl = 'https://pub.dev',
    this.requestTimeout = const Duration(seconds: 15),
  }) : _client = httpClient ?? http.Client(),
       _ownsClient = httpClient == null,
       _cache = cache ?? DiskCache(),
       baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), '');

  final http.Client _client;
  final bool _ownsClient;
  final DiskCache _cache;
  final String baseUrl;
  final Duration requestTimeout;

  static const _headers = {
    'Accept': 'application/vnd.pub.v2+json, application/json',
    'User-Agent':
        'pubpilot/$pubpilotVersion (+https://github.com/alisinaee/pubpilot)',
  };

  /// Fetches `/api/packages/<name>`. Returns `null` if the package does not
  /// exist on pub.dev (HTTP 404 — i.e., unpublished / first publish).
  Future<PubPackageInfo?> getPackage(
    String name, {
    bool useCache = true,
  }) async {
    final json = await _getJson(
      '/api/packages/${Uri.encodeComponent(name)}',
      useCache: useCache,
      allowNotFound: true,
    );
    if (json == null) return null;
    return PubPackageInfo.fromJson(json);
  }

  /// Fetches `/api/packages/<name>/score`. Returns `null` on 404.
  Future<PubScore?> getScore(String name, {bool useCache = true}) async {
    final json = await _getJson(
      '/api/packages/${Uri.encodeComponent(name)}/score',
      useCache: useCache,
      allowNotFound: true,
    );
    if (json == null) return null;
    return PubScore.fromJson(json);
  }

  /// Fetches `/api/packages/<name>/metrics`. Returns raw JSON map or `null` on 404.
  Future<Map<String, Object?>?> getMetrics(
    String name, {
    bool useCache = true,
  }) => _getJson(
    '/api/packages/${Uri.encodeComponent(name)}/metrics',
    useCache: useCache,
    allowNotFound: true,
  );

  /// Fetches the current score and the version it was computed for.
  ///
  /// `ready` is true once pub.dev has analyzed [version] itself. pub.dev only
  /// reports this for the latest stable version of a package.
  Future<({PubScore? score, bool ready})> getVersionScore(
    String name,
    String version,
  ) async {
    final metrics = await getMetrics(name, useCache: false);
    final score = metrics?['score'];
    final card = metrics?['scorecard'];
    return (
      score: score is Map<String, Object?> ? PubScore.fromJson(score) : null,
      ready:
          card is Map<String, Object?> &&
          card['packageVersion'] == version &&
          card['panaReport'] is Map,
    );
  }

  /// Whether [error] is a short failure (network, timeout, rate limit or
  /// server error) that is worth retrying.
  static bool isTransient(Object error) {
    if (error is PubpilotTimeoutException) return true;
    if (error is! PubpilotException) return false;
    final status = error.details?['statusCode'];
    return error.details?['network'] == true ||
        status is int && (status == 429 || status >= 500);
  }

  /// Fetches `/api/packages/<name>/advisories`.
  Future<List<PubAdvisory>> getAdvisories(
    String name, {
    bool useCache = true,
  }) async {
    final json = await _getJson(
      '/api/packages/${Uri.encodeComponent(name)}/advisories',
      useCache: useCache,
      allowNotFound: true,
    );
    if (json == null) return const [];
    final list = json['advisories'];
    if (list is! List) return const [];
    return [
      for (final item in list)
        if (item is Map<String, Object?>) PubAdvisory.fromJson(item),
    ];
  }

  /// Fetches `/api/packages/<name>/publisher`. Returns verified publisher ID or `null`.
  Future<String?> getPublisher(String name, {bool useCache = true}) async {
    final json = await _getJson(
      '/api/packages/${Uri.encodeComponent(name)}/publisher',
      useCache: useCache,
      allowNotFound: true,
    );
    final id = json?['publisherId']?.toString().trim();
    return (id != null && id.isNotEmpty) ? id : null;
  }

  /// Fetches package info, score, publisher, and advisories concurrently.
  Future<PackageHealthReport> getHealth(
    String name, {
    bool useCache = true,
  }) async {
    final pkg = await getPackage(name, useCache: useCache);
    if (pkg == null) {
      return PackageHealthReport(
        name: name,
        existsOnPubDev: false,
        pubDevUrl: '$baseUrl/packages/$name',
      );
    }

    final results = await Future.wait<Object?>([
      getScore(name, useCache: useCache),
      getPublisher(name, useCache: useCache),
      getAdvisories(name, useCache: useCache),
    ]);

    return PackageHealthReport(
      name: name,
      existsOnPubDev: true,
      packageInfo: pkg,
      score: results[0] as PubScore?,
      publisherId: results[1] as String?,
      advisories: results[2]! as List<PubAdvisory>,
      pubDevUrl: '$baseUrl/packages/$name',
    );
  }

  /// Searches pub.dev for [query] and enriches the top [limit] hits with score
  /// and latest version metadata.
  Future<List<PubSearchItem>> search(
    String query, {
    int limit = 10,
    int page = 1,
    bool enrich = true,
    bool useCache = true,
  }) async {
    final encoded = Uri.encodeQueryComponent(query);
    final json = await _getJson(
      '/api/search?q=$encoded&page=$page',
      useCache: useCache,
    );
    final rawList = json?['packages'];
    if (rawList is! List) return const [];

    final names =
        <String>[
          for (final item in rawList)
            if (item is Map<String, Object?> && item['package'] is String)
              item['package']! as String,
        ].take(limit).toList();

    if (!enrich || names.isEmpty) {
      return [for (final n in names) PubSearchItem(name: n)];
    }

    final enriched = await Future.wait(
      names.map((n) async {
        final pair = await Future.wait<Object?>([
          getPackage(n, useCache: useCache),
          getScore(n, useCache: useCache),
        ]);
        final pkg = pair[0] as PubPackageInfo?;
        final score = pair[1] as PubScore?;
        return PubSearchItem(
          name: n,
          latestVersion: pkg?.latestVersion,
          description: pkg?.description,
          grantedPoints: score?.grantedPoints,
          maxPoints: score?.maxPoints,
          likeCount: score?.likeCount,
        );
      }),
    );
    return enriched;
  }

  /// Polls pub.dev until [version] of [packageName] is live (and optionally
  /// until pub.dev has scored that version). Short network failures are
  /// retried until [timeout].
  Future<WatchResult> waitForVersion(
    String packageName,
    String version, {
    Duration timeout = const Duration(minutes: 5),
    Duration pollInterval = const Duration(seconds: 5),
    bool waitForScore = false,
    Future<void> Function(Duration)? sleep,
  }) async {
    final sw = Stopwatch()..start();
    final delay = sleep ?? Future<void>.delayed;
    var slept = Duration.zero;
    var attempts = 0;
    var found = false;
    String? lastError;

    while (true) {
      attempts++;
      try {
        if (!found) {
          final pkg = await getPackage(packageName, useCache: false);
          found = pkg != null && pkg.hasVersion(version);
        }
        if (found) {
          var scoreReady = true;
          PubScore? score;
          if (waitForScore) {
            final state = await getVersionScore(packageName, version);
            score = state.score;
            scoreReady = state.ready;
          } else {
            score = await getScore(packageName, useCache: false);
          }
          if (scoreReady) {
            return WatchResult(
              packageName: packageName,
              version: version,
              found: true,
              scoreReady: scoreReady,
              elapsed: sw.elapsed,
              attempts: attempts,
              url: '$baseUrl/packages/$packageName/versions/$version',
              score: score,
            );
          }
        }
        lastError = null;
      } on PubpilotException catch (e) {
        if (!isTransient(e)) rethrow;
        lastError = e.message;
      }

      final elapsed = sw.elapsed > slept ? sw.elapsed : slept;
      if (elapsed >= timeout) {
        throw PubpilotTimeoutException(
          'Timed out after ${elapsed.inSeconds}s waiting for '
          '${found ? 'the score of ' : ''}$packageName $version on $baseUrl.'
          '${lastError == null ? '' : ' Last error: $lastError'}',
          details: {
            'package': packageName,
            'version': version,
            'attempts': attempts,
            'found': found,
            if (lastError != null) 'lastError': lastError,
          },
        );
      }

      final remaining = timeout - elapsed;
      final pause = remaining < pollInterval ? remaining : pollInterval;
      await delay(pause);
      slept += pause;
    }
  }

  Future<Map<String, Object?>?> _getJson(
    String pathAndQuery, {
    bool useCache = true,
    bool allowNotFound = false,
  }) async {
    final url = '$baseUrl$pathAndQuery';
    final cacheKey = 'pubapi:$url';
    if (useCache) {
      final cached = await _cache.get(cacheKey);
      if (cached is Map<String, Object?>) {
        return cached;
      }
    }

    http.Response response;
    try {
      response = await _client
          .get(Uri.parse(url), headers: _headers)
          .timeout(requestTimeout);
    } on TimeoutException {
      throw PubpilotTimeoutException('Request to $url timed out.');
    } on Exception catch (e) {
      throw PubpilotException(
        Redactor.redact('Failed to reach $url: $e'),
        details: const {'network': true},
      );
    }

    if (response.statusCode == 404 && allowNotFound) {
      return null;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw PubpilotException(
        'pub.dev API error (${response.statusCode}) for $pathAndQuery.',
        details: {'statusCode': response.statusCode, 'url': url},
      );
    }

    Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException catch (e) {
      throw PubpilotException('Invalid JSON from $url: ${e.message}');
    }
    if (decoded is! Map<String, Object?>) {
      throw PubpilotException('Unexpected JSON root from $url.');
    }

    if (useCache) {
      await _cache.set(cacheKey, decoded);
    }
    return decoded;
  }

  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }
}
