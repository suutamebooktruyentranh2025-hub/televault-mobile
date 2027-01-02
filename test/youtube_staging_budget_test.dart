import 'package:flutter_test/flutter_test.dart';
import 'package:televault/services/youtube/youtube_staging_budget.dart';

void main() {
  test('estimatePeakFootprintBytes accounts for plain (2x) and encrypted (3x)', () {
    expect(YoutubeStagingBudget.estimatePeakFootprintBytes(0, encryptEnabled: false), 0);
    expect(YoutubeStagingBudget.estimatePeakFootprintBytes(-5, encryptEnabled: true), 0);
    expect(
      YoutubeStagingBudget.estimatePeakFootprintBytes(100, encryptEnabled: false),
      200,
    );
    expect(
      YoutubeStagingBudget.estimatePeakFootprintBytes(100, encryptEnabled: true),
      300,
    );
  });

  test('canPrefetch rejects unknown sizes, unknown free space, and tight budgets', () {
    const gib = 1024 * 1024 * 1024;
    const mib = 1024 * 1024;

    expect(
      YoutubeStagingBudget.canPrefetch(
        estimatedBytes: null,
        freeDiskBytes: 10 * gib,
        encryptEnabled: false,
      ),
      isFalse,
    );
    expect(
      YoutubeStagingBudget.canPrefetch(
        estimatedBytes: 0,
        freeDiskBytes: 10 * gib,
        encryptEnabled: false,
      ),
      isFalse,
    );
    expect(
      YoutubeStagingBudget.canPrefetch(
        estimatedBytes: 50 * mib,
        freeDiskBytes: null,
        encryptEnabled: false,
      ),
      isFalse,
    );
    // 200 MiB * 3 = 600 MiB > 512 MiB prefetch budget
    expect(
      YoutubeStagingBudget.canPrefetch(
        estimatedBytes: 200 * mib,
        freeDiskBytes: 10 * gib,
        encryptEnabled: true,
      ),
      isFalse,
    );
    // 200 MiB * 2 = 400 MiB <= 512 MiB, plenty of free space
    expect(
      YoutubeStagingBudget.canPrefetch(
        estimatedBytes: 200 * mib,
        freeDiskBytes: 2 * gib,
        encryptEnabled: false,
      ),
      isTrue,
    );
    // Free disk minus needed (200 * 2 = 400) is 400 < 512 MiB safety reserve
    expect(
      YoutubeStagingBudget.canPrefetch(
        estimatedBytes: 200 * mib,
        freeDiskBytes: 800 * mib,
        encryptEnabled: false,
      ),
      isFalse,
    );
    // Active staging pushes footprint over budget
    expect(
      YoutubeStagingBudget.canPrefetch(
        estimatedBytes: 200 * mib,
        freeDiskBytes: 2 * gib,
        encryptEnabled: false,
        activeStagingBytes: 200 * mib,
      ),
      isFalse,
    );
  });
}
