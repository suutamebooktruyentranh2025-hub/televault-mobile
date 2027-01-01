import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('build-release.yml enforces verified Android release keystore on v* tags', () {
    final workflow = File('.github/workflows/build-release.yml').readAsStringSync();

    // Must check tag builds and fail when keystore secrets are absent.
    expect(workflow, contains('GITHUB_REF: \${{ github.ref }}'));
    expect(workflow, contains('refs/tags/v*'));
    expect(workflow, contains('ANDROID_KEYSTORE_BASE64'));
    expect(workflow, contains('ANDROID_KEYSTORE_PASSWORD'));
    expect(workflow, contains('ANDROID_KEY_ALIAS'));

    // Must validate decoded keystore integrity, password, and alias before Gradle runs.
    final verifyIdx = workflow.indexOf('keytool -list');
    final buildIdx = workflow.indexOf('flutter build apk --release');
    expect(verifyIdx, greaterThan(0));
    expect(buildIdx, greaterThan(verifyIdx));
    expect(workflow, contains('test -s "\$RUNNER_TEMP/upload-keystore.jks"'));

    // Must refuse tag builds without release signing secrets.
    expect(
      workflow,
      contains('Error: Android release signing secrets are required for v* tag builds'),
    );

    // Must always clean up the decoded keystore file.
    final cleanupIdx = workflow.indexOf('Cleanup Decoded Keystore');
    expect(cleanupIdx, greaterThan(0));
    final cleanupSnippet = workflow.substring(cleanupIdx, cleanupIdx + 160);
    expect(cleanupSnippet, contains('if: always()'));
    expect(cleanupSnippet, contains('rm -f "\$RUNNER_TEMP/upload-keystore.jks"'));
  });
}
