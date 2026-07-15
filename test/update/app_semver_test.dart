import 'package:flutter_test/flutter_test.dart';
import 'package:televault/update/app_semver.dart';

void main() {
  test('compares standard dotted versions accurately', () {
    expect(isNewerSemver('1.0.1', '1.0.0'), isTrue);
    expect(isNewerSemver('1.1.0', '1.0.9'), isTrue);
    expect(isNewerSemver('2.0.0', '1.9.9'), isTrue);
    expect(isNewerSemver('v1.2.0', '1.1.9'), isTrue);
    expect(isNewerSemver('1.0.0', '1.0.0'), isFalse);
    expect(isNewerSemver('1.0.0', '1.0.1'), isFalse);
    expect(isNewerSemver('1.2', '1.2.0'), isFalse);
    expect(isNewerSemver('1.2.1', '1.2'), isTrue);
  });

  test('strips build metadata before numeric comparison', () {
    expect(isNewerSemver('1.0.0+56', '1.0.0+1'), isFalse);
    expect(isNewerSemver('1.0.0+99', '1.0.1'), isFalse);
    expect(isNewerSemver('1.0.1+2', '1.0.0+56'), isTrue);
  });

  test('orders prerelease tags below stable release', () {
    expect(isNewerSemver('1.0.1', '1.0.1-beta.1'), isTrue);
    expect(isNewerSemver('1.0.1-beta.1', '1.0.1'), isFalse);
    expect(isNewerSemver('1.0.1-beta.2', '1.0.1-beta.1'), isTrue);
    expect(isNewerSemver('1.0.1-beta.10', '1.0.1-beta.2'), isTrue);
    expect(isNewerSemver('1.0.1-rc.1', '1.0.1-beta.9'), isTrue);
    expect(isNewerSemver('1.0.1-alpha.1', '1.0.1-beta.1'), isFalse);
    expect(isNewerSemver('1.0.0-alpha.1', '1.0.0-alpha'), isTrue);
    expect(isNewerSemver('1.0.0-alpha', '1.0.0-alpha.1'), isFalse);
    expect(isNewerSemver('1.0.0-alpha', '1.0.0-1'), isTrue);
    expect(isNewerSemver('1.0.0-1', '1.0.0-alpha'), isFalse);
  });

  test('validates strict SemVer and handles huge BigInt components', () {
    for (final invalid in ['', 'abc', 'release-1.2.0', '1.2a3.0', '1..2']) {
      expect(isValidSemver(invalid), isFalse, reason: invalid);
      expect(isNewerSemver(invalid, '1.0.0'), isFalse, reason: invalid);
    }
    expect(isValidSemver('v1.2.3-beta.1+42'), isTrue);
    expect(isValidSemver('99999999999999999999999.0.0'), isTrue);
    expect(isNewerSemver('99999999999999999999999.0.0', '1.0.0'), isTrue);
    expect(
      isNewerSemver('99999999999999999999999.0.1', '99999999999999999999999.0.0'),
      isTrue,
    );
  });
}
