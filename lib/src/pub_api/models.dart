/// Summary of a published version on pub.dev.
class PubVersionInfo {
  const PubVersionInfo({
    required this.version,
    required this.retracted,
    this.published,
    this.archiveUrl,
  });

  final String version;
  final bool retracted;
  final DateTime? published;
  final String? archiveUrl;

  factory PubVersionInfo.fromJson(Map<String, Object?> json) {
    final publishedRaw = json['published']?.toString();
    return PubVersionInfo(
      version: json['version']?.toString() ?? '',
      retracted: json['retracted'] == true,
      published: publishedRaw != null ? DateTime.tryParse(publishedRaw) : null,
      archiveUrl: json['archive_url']?.toString(),
    );
  }

  Map<String, Object?> toJson() => {
    'version': version,
    'retracted': retracted,
    if (published != null) 'published': published!.toUtc().toIso8601String(),
  };
}

/// Package record from `GET /api/packages/<name>`.
class PubPackageInfo {
  const PubPackageInfo({
    required this.name,
    required this.latestVersion,
    required this.isDiscontinued,
    required this.versions,
    this.replacedBy,
    this.description,
    this.repository,
    this.homepage,
    this.latestPublished,
  });

  final String name;
  final String latestVersion;
  final bool isDiscontinued;
  final String? replacedBy;
  final String? description;
  final String? repository;
  final String? homepage;
  final DateTime? latestPublished;
  final List<PubVersionInfo> versions;

  bool hasVersion(String version) => versions.any((v) => v.version == version);

  factory PubPackageInfo.fromJson(Map<String, Object?> json) {
    final latest = json['latest'];
    final latestMap =
        latest is Map<String, Object?> ? latest : const <String, Object?>{};
    final latestPubspec =
        latestMap['pubspec'] is Map<String, Object?>
            ? latestMap['pubspec']! as Map<String, Object?>
            : const <String, Object?>{};
    final versionsRaw = json['versions'];
    final versions = <PubVersionInfo>[
      if (versionsRaw is List)
        for (final item in versionsRaw)
          if (item is Map<String, Object?>) PubVersionInfo.fromJson(item),
    ];
    final latestPubStr = latestMap['published']?.toString();
    return PubPackageInfo(
      name: json['name']?.toString() ?? '',
      latestVersion: latestMap['version']?.toString() ?? '',
      isDiscontinued: json['isDiscontinued'] == true,
      replacedBy: json['replacedBy']?.toString(),
      description: latestPubspec['description']?.toString(),
      repository: latestPubspec['repository']?.toString(),
      homepage: latestPubspec['homepage']?.toString(),
      latestPublished:
          latestPubStr != null ? DateTime.tryParse(latestPubStr) : null,
      versions: versions,
    );
  }

  Map<String, Object?> toJson() => {
    'name': name,
    'latestVersion': latestVersion,
    'isDiscontinued': isDiscontinued,
    if (replacedBy != null) 'replacedBy': replacedBy,
    if (latestPublished != null)
      'latestPublished': latestPublished!.toUtc().toIso8601String(),
    'versionCount': versions.length,
    'recentVersions': versions.reversed.take(5).map((v) => v.toJson()).toList(),
  };
}

/// Score record from `GET /api/packages/<name>/score`.
class PubScore {
  const PubScore({
    required this.grantedPoints,
    required this.maxPoints,
    required this.likeCount,
    required this.downloadCount30Days,
    required this.tags,
    this.lastUpdated,
  });

  final int grantedPoints;
  final int maxPoints;
  final int likeCount;
  final int downloadCount30Days;
  final List<String> tags;
  final DateTime? lastUpdated;

  factory PubScore.fromJson(Map<String, Object?> json) {
    final tagsRaw = json['tags'];
    final updated = json['lastUpdated']?.toString();
    return PubScore(
      grantedPoints: (json['grantedPoints'] as num?)?.toInt() ?? 0,
      maxPoints: (json['maxPoints'] as num?)?.toInt() ?? 160,
      likeCount: (json['likeCount'] as num?)?.toInt() ?? 0,
      downloadCount30Days: (json['downloadCount30Days'] as num?)?.toInt() ?? 0,
      tags: [
        if (tagsRaw is List)
          for (final t in tagsRaw)
            if (t is String) t,
      ],
      lastUpdated: updated != null ? DateTime.tryParse(updated) : null,
    );
  }

  Map<String, Object?> toJson() => {
    'grantedPoints': grantedPoints,
    'maxPoints': maxPoints,
    'likeCount': likeCount,
    'downloadCount30Days': downloadCount30Days,
    'tags': tags,
    if (lastUpdated != null)
      'lastUpdated': lastUpdated!.toUtc().toIso8601String(),
  };
}

/// Security advisory record from `GET /api/packages/<name>/advisories`.
class PubAdvisory {
  const PubAdvisory({
    required this.id,
    required this.summary,
    this.severity,
    this.affectedVersions = const [],
  });

  final String id;
  final String summary;
  final String? severity;
  final List<String> affectedVersions;

  factory PubAdvisory.fromJson(Map<String, Object?> json) {
    final affected = <String>[];
    final affectedList = json['affected'];
    if (affectedList is List) {
      for (final entry in affectedList) {
        if (entry is Map<String, Object?> && entry['versions'] is List) {
          for (final v in entry['versions']! as List) {
            if (v is String) affected.add(v);
          }
        }
      }
    }
    return PubAdvisory(
      id: json['id']?.toString() ?? 'unknown',
      summary: json['summary']?.toString() ?? '',
      severity:
          json['database_specific'] is Map<String, Object?>
              ? (json['database_specific']! as Map<String, Object?>)['severity']
                  ?.toString()
              : null,
      affectedVersions: affected,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'summary': summary,
    if (severity != null) 'severity': severity,
    if (affectedVersions.isNotEmpty) 'affectedVersions': affectedVersions,
  };
}

/// Combined live health snapshot for a single pub.dev package.
class PackageHealthReport {
  const PackageHealthReport({
    required this.name,
    required this.existsOnPubDev,
    this.packageInfo,
    this.score,
    this.publisherId,
    this.advisories = const [],
    this.pubDevUrl,
  });

  final String name;
  final bool existsOnPubDev;
  final PubPackageInfo? packageInfo;
  final PubScore? score;
  final String? publisherId;
  final List<PubAdvisory> advisories;
  final String? pubDevUrl;

  Map<String, Object?> toJson() => {
    'name': name,
    'existsOnPubDev': existsOnPubDev,
    'pubDevUrl': pubDevUrl ?? 'https://pub.dev/packages/$name',
    if (packageInfo != null) 'package': packageInfo!.toJson(),
    if (score != null) 'score': score!.toJson(),
    if (publisherId != null) 'publisherId': publisherId,
    'advisoryCount': advisories.length,
    if (advisories.isNotEmpty)
      'advisories': advisories.map((a) => a.toJson()).toList(),
  };
}

/// A single item from `GET /api/search?q=...`.
class PubSearchItem {
  const PubSearchItem({
    required this.name,
    this.latestVersion,
    this.description,
    this.grantedPoints,
    this.maxPoints,
    this.likeCount,
  });

  final String name;
  final String? latestVersion;
  final String? description;
  final int? grantedPoints;
  final int? maxPoints;
  final int? likeCount;

  Map<String, Object?> toJson() => {
    'name': name,
    if (latestVersion != null) 'latestVersion': latestVersion,
    if (description != null) 'description': description,
    if (grantedPoints != null) 'grantedPoints': grantedPoints,
    if (maxPoints != null) 'maxPoints': maxPoints,
    if (likeCount != null) 'likeCount': likeCount,
    'url': 'https://pub.dev/packages/$name',
  };
}

/// Result of polling pub.dev until a version (and optionally its score) appears.
class WatchResult {
  const WatchResult({
    required this.packageName,
    required this.version,
    required this.found,
    required this.scoreReady,
    required this.elapsed,
    required this.attempts,
    required this.url,
    this.score,
  });

  final String packageName;
  final String version;
  final bool found;
  final bool scoreReady;
  final Duration elapsed;
  final int attempts;
  final String url;
  final PubScore? score;

  Map<String, Object?> toJson() => {
    'package': packageName,
    'version': version,
    'found': found,
    'scoreReady': scoreReady,
    'elapsedMs': elapsed.inMilliseconds,
    'attempts': attempts,
    'url': url,
    if (score != null) 'score': score!.toJson(),
  };
}
