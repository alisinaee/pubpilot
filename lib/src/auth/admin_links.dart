import '../workspace/models.dart';
import '../workspace/workspace_resolver.dart';

/// Direct pub.dev Web Admin deep-links and copy-pasteable configuration values
/// for actions that pub.dev restricts to browser web-session cookies.
class AdminLinksBundle {
  const AdminLinksBundle({
    required this.packageName,
    required this.adminUrl,
    required this.packageUrl,
    required this.suggestedTagPattern,
    required this.actions,
    this.githubRepository,
    this.githubEnvironment,
  });

  final String packageName;
  final String adminUrl;
  final String packageUrl;
  final String? githubRepository;
  final String suggestedTagPattern;
  final String? githubEnvironment;
  final Map<String, Map<String, Object?>> actions;

  Map<String, Object?> toJson() => {
    'package': packageName,
    'packageUrl': packageUrl,
    'adminUrl': adminUrl,
    'note':
        'pub.dev restricts package admin actions (OIDC setup, retraction, '
        'discontinuation, uploaders, publisher transfers) to authenticated '
        'browser sessions. Use the direct links and exact values below.',
    'suggestedOidcConfig': {
      'githubRepository': githubRepository ?? '<owner>/<repo>',
      'tagPattern': suggestedTagPattern,
      if (githubEnvironment != null) 'environment': githubEnvironment,
    },
    'actions': actions,
  };
}

/// Builds exact pub.dev Web Admin deep-links and config templates.
class AdminLinksGenerator {
  const AdminLinksGenerator({this.baseUrl = 'https://pub.dev'});

  final String baseUrl;

  AdminLinksBundle generate({
    required PackageInfo package,
    required WorkspaceInfo workspace,
    String? tagPatternOverride,
    String? githubEnvironment,
    String? versionToRetract,
    String? replacedBy,
  }) {
    final cleanBase = baseUrl.replaceAll(RegExp(r'/+$'), '');
    final slug =
        WorkspaceResolver.extractGitHubSlug(package.repository ?? '') ??
        workspace.gitRemoteSlug;
    // pub.dev tag patterns only know `{{version}}`, so expand `{{name}}` here.
    final tagPattern = (tagPatternOverride ??
            (workspace.isMultiPackage
                ? '{{name}}-v{{version}}'
                : 'v{{version}}'))
        .replaceAll('{{name}}', package.name);
    final environment =
        (githubEnvironment?.isEmpty ?? true) ? null : githubEnvironment;
    final adminUrl = '$cleanBase/packages/${package.name}/admin';
    final pkgUrl = '$cleanBase/packages/${package.name}';

    return AdminLinksBundle(
      packageName: package.name,
      adminUrl: adminUrl,
      packageUrl: pkgUrl,
      githubRepository: slug,
      suggestedTagPattern: tagPattern,
      githubEnvironment: environment,
      actions: {
        'enable_github_oidc': {
          'url': adminUrl,
          'section':
              'Automated publishing -> Enable publishing from GitHub Actions',
          'fields': {
            'Repository': slug ?? '<owner>/<repo>',
            'Tag pattern': tagPattern,
            if (environment != null) 'Environment': environment,
          },
          'requirement':
              'Package must have been published at least once manually via `dart pub publish`.',
        },
        'enable_gcp_service_account': {
          'url': adminUrl,
          'section':
              'Automated publishing -> Enable publishing from Google Cloud',
          'fields': {
            'Service account email': '<name>@<project>.iam.gserviceaccount.com',
          },
        },
        'retract_version': {
          'url': adminUrl,
          'section': 'Retract Package Version',
          'version': versionToRetract ?? package.version ?? '<version>',
          'policy':
              'Versions can only be retracted within 7 days of publishing and '
              'cannot be permanently deleted.',
        },
        'discontinue_package': {
          'url': adminUrl,
          'section': 'Discontinue Package',
          if (replacedBy != null) 'replacedBy': replacedBy,
        },
        'manage_uploaders_and_publisher': {
          'url': adminUrl,
          'section': 'Uploaders / Transfer to Verified Publisher',
          'createPublisherUrl': '$cleanBase/create-publisher',
        },
      },
    );
  }
}
