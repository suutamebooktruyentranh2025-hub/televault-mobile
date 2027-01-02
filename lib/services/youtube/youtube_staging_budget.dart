/// Conservative staging disk budget for bounded YouTube video prefetching.
///
/// Allows preparing at most one next video concurrently while the current
/// video is uploading, only when both the estimated footprint fits inside
/// [kYoutubePrefetchBudgetBytes] and at least [kYoutubeMinFreeDiskBytes] remain
/// free on the staging filesystem.
const int kYoutubePrefetchBudgetBytes = 512 * 1024 * 1024;
const int kYoutubeMinFreeDiskBytes = 512 * 1024 * 1024;

class YoutubeStagingBudget {
  YoutubeStagingBudget._();

  /// Computes the estimated peak staging footprint (bytes) for downloading,
  /// optionally muxing, and optionally encrypting a video of [estimatedBytes].
  ///
  /// Uses conservative multipliers:
  /// - plain: `2x` (tracks + muxed output)
  /// - encrypted: `3x` (tracks + muxed output + `.tvenc` copy during upload)
  static int estimatePeakFootprintBytes(
    int estimatedBytes, {
    required bool encryptEnabled,
  }) {
    if (estimatedBytes <= 0) return 0;
    return estimatedBytes * (encryptEnabled ? 3 : 2);
  }

  /// Returns `true` only when prefetching a video of [estimatedBytes] is safe.
  ///
  /// Unknown sizes (`null` or `<= 0`) or unknown free disk space (`null`) always
  /// return `false` so playback/sync falls back to sequential download+upload.
  static bool canPrefetch({
    required int? estimatedBytes,
    required int? freeDiskBytes,
    required bool encryptEnabled,
    int activeStagingBytes = 0,
    int prefetchBudgetBytes = kYoutubePrefetchBudgetBytes,
    int minFreeDiskBytes = kYoutubeMinFreeDiskBytes,
  }) {
    if (estimatedBytes == null || estimatedBytes <= 0) return false;
    if (freeDiskBytes == null || freeDiskBytes <= 0) return false;
    final needed = estimatePeakFootprintBytes(
      estimatedBytes,
      encryptEnabled: encryptEnabled,
    );
    final totalFootprint = needed + (activeStagingBytes > 0 ? activeStagingBytes : 0);
    if (totalFootprint > prefetchBudgetBytes) return false;
    if (freeDiskBytes - needed < minFreeDiskBytes) return false;
    return true;
  }
}
