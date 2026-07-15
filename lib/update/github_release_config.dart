/// GitHub Releases repository used for in-app update checks.
///
/// Override at build time with:
/// `--dart-define=TELEVAULT_RELEASES_REPO=owner/repo`
const String kTeleVaultReleasesRepo = String.fromEnvironment(
  'TELEVAULT_RELEASES_REPO',
  defaultValue: 'suutamebooktruyentranh2025-hub/televault-mobile',
);

final RegExp _kRepoSlugRe = RegExp(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$');

/// Returns true when [repo] is a valid `owner/repo` slug.
bool isValidGitHubRepoSlug(String repo) => _kRepoSlugRe.hasMatch(repo.trim());

String get _validatedRepo {
  final trimmed = kTeleVaultReleasesRepo.trim();
  if (!isValidGitHubRepoSlug(trimmed)) {
    throw ArgumentError.value(
      kTeleVaultReleasesRepo,
      'TELEVAULT_RELEASES_REPO',
      'Must match owner/repo',
    );
  }
  return trimmed;
}

/// GitHub Releases API endpoint returning metadata and downloadable assets
/// for the latest published release.
Uri get teleVaultGitHubLatestReleaseApiUri => Uri.parse(
      'https://api.github.com/repos/$_validatedRepo/releases/latest',
    );

/// Human-facing GitHub Releases page fallback when an installer asset is not
/// attached yet or when rate-limited.
Uri get teleVaultGitHubReleasesPageUri => Uri.parse(
      'https://github.com/$_validatedRepo/releases/latest',
    );

const Set<String> _kTrustedGitHubApiHosts = <String>{
  'api.github.com',
  'github.com',
};

const Set<String> _kTrustedGitHubDownloadHosts = <String>{
  'github.com',
  'api.github.com',
  'objects.githubusercontent.com',
  'objects-origin.githubusercontent.com',
  'release-assets.githubusercontent.com',
  'github-releases.githubusercontent.com',
  'codeload.github.com',
};

// Matches C0/C1/DEL control chars as well as single- and double-encoded forms.
final RegExp _kControlCharRe = RegExp(
  r'[\x00-\x1f\x7f-\x9f]|%(?:0[0-9a-fA-F]|1[0-9a-fA-F]|7[fF]|[89][0-9a-fA-F])|%25(?:0[0-9a-fA-F]|1[0-9a-fA-F]|7[fF]|[89][0-9a-fA-F])',
);

/// Validates that [uri] points to a trusted GitHub HTTPS endpoint (without
/// userinfo, custom port, or control characters). When [expectedRepo] is
/// provided and host is `github.com` or `api.github.com`, verifies the path
/// stays scoped under that repository.
bool isTrustedGitHubReleaseUri(
  Uri uri, {
  bool allowCdn = false,
  String? expectedRepo,
}) {
  final String raw = uri.toString();
  if (_kControlCharRe.hasMatch(raw)) return false;
  if (uri.scheme.toLowerCase() != 'https') return false;
  if (uri.userInfo.isNotEmpty || uri.hasPort) return false;
  final String host = uri.host.trim().toLowerCase();
  if (host.isEmpty) return false;
  final bool hostAllowed = allowCdn
      ? _kTrustedGitHubDownloadHosts.contains(host)
      : _kTrustedGitHubApiHosts.contains(host);
  if (!hostAllowed) return false;

  if (expectedRepo != null && expectedRepo.trim().isNotEmpty) {
    final repoLower = expectedRepo.trim().toLowerCase();
    if (!isValidGitHubRepoSlug(repoLower)) return false;
    final pathLower = uri.path.toLowerCase();
    if (host == 'github.com' &&
        !pathLower.startsWith('/$repoLower/')) {
      return false;
    }
    if (host == 'api.github.com' &&
        !pathLower.startsWith('/repos/$repoLower/')) {
      return false;
    }
  }
  return true;
}
