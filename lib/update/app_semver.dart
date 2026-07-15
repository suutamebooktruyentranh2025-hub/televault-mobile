final RegExp _kStrictSemverRe = RegExp(
  r'^[vV]*(\d+(?:\.\d+)*)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z.-]+)?$',
);

/// Returns true when [raw] parses as a strict dotted SemVer string (with
/// optional leading `v`, `-prerelease`, and `+build` metadata).
bool isValidSemver(String raw) => _kStrictSemverRe.hasMatch(raw.trim());

/// Compares semantic versions following SemVer 2.0.0 core and prerelease rules.
///
/// Strips leading `v`/`V` prefixes and `+build` metadata before parsing so
/// `1.0.0+56` never compares as `1.0.56`. Uses `BigInt` for numeric segments so
/// arbitrarily large version components never overflow.
bool isNewerSemver(String remote, String local) {
  final _ParsedSemver? r = _parseSemver(remote);
  final _ParsedSemver? l = _parseSemver(local);
  if (r == null) return false;
  if (l == null) return true;

  final int coreLen = r.core.length > l.core.length ? r.core.length : l.core.length;
  for (int i = 0; i < coreLen; i++) {
    final BigInt rv = i < r.core.length ? r.core[i] : BigInt.zero;
    final BigInt lv = i < l.core.length ? l.core[i] : BigInt.zero;
    if (rv > lv) return true;
    if (rv < lv) return false;
  }

  // Identical core version: stable release > prerelease.
  if (r.prerelease.isEmpty && l.prerelease.isEmpty) return false;
  if (r.prerelease.isEmpty) return true;
  if (l.prerelease.isEmpty) return false;

  final int preLen = r.prerelease.length > l.prerelease.length
      ? r.prerelease.length
      : l.prerelease.length;
  for (int i = 0; i < preLen; i++) {
    if (i >= r.prerelease.length) return false;
    if (i >= l.prerelease.length) return true;

    final String rp = r.prerelease[i];
    final String lp = l.prerelease[i];
    if (rp == lp) continue;

    final BigInt? rn = _tryParseUnsignedInt(rp);
    final BigInt? ln = _tryParseUnsignedInt(lp);
    if (rn != null && ln != null) return rn > ln;
    if (rn != null) return false;
    if (ln != null) return true;
    return rp.compareTo(lp) > 0;
  }

  return false;
}

final RegExp _kDigitsOnlyRe = RegExp(r'^\d+$');

BigInt? _tryParseUnsignedInt(String s) {
  if (!_kDigitsOnlyRe.hasMatch(s)) return null;
  return BigInt.tryParse(s);
}

final class _ParsedSemver {
  const _ParsedSemver(this.core, this.prerelease);

  final List<BigInt> core;
  final List<String> prerelease;
}

_ParsedSemver? _parseSemver(String raw) {
  final Match? match = _kStrictSemverRe.firstMatch(raw.trim());
  if (match == null) return null;

  final String corePart = match.group(1)!;
  final String? prePart = match.group(2);

  final List<BigInt> core = corePart
      .split('.')
      .map((String s) => BigInt.parse(s))
      .toList(growable: false);

  final List<String> prerelease = prePart == null || prePart.isEmpty
      ? const <String>[]
      : prePart.split('.').toList(growable: false);

  return _ParsedSemver(core, prerelease);
}
