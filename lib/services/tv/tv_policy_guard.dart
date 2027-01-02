import 'tv_pairing_models.dart';
import 'tv_pin_lock_controller.dart';

/// Access decision returned by [TvPolicyGuard] before any data read or playback.
enum TvAccessDecision {
  allowed,
  requiresPin,
  denied,
}

/// Centralized, default-deny authorization gate for Android TV.
///
/// Every vault operation (open, sync, list, search, thumbnail, continue-watching,
/// media URI, playback, cache read) MUST pass through this guard.
final class TvPolicyGuard {
  TvPolicyGuard({
    required TvPinLockController pinLock,
    TvVaultPolicy? initialPolicy,
  })  : _pinLock = pinLock,
        _policy = initialPolicy;

  final TvPinLockController _pinLock;
  TvVaultPolicy? _policy;
  int _generation = 0;

  TvVaultPolicy? get policy => _policy;
  int get policyGeneration => _generation;

  /// Updates the active policy, bumps [policyGeneration] to invalidate stale
  /// in-flight async work, and returns the set of newly revoked vault IDs.
  Set<int> updatePolicy(TvVaultPolicy next) {
    final prevAllowed = _policy?.allowedVaultIds ?? const <int>{};
    final revoked = prevAllowed.difference(next.allowedVaultIds);
    _policy = next;
    _generation++;
    _pinLock.lockAll();
    return revoked;
  }

  void clearPolicy() {
    _policy = null;
    _generation++;
    _pinLock.lockAll();
  }

  /// Checks whether [chatId] may be accessed right now given [policy] and
  /// the current PIN unlock state.
  TvAccessDecision evaluate(int chatId) {
    final p = _policy;
    if (p == null) return TvAccessDecision.denied;
    final level = p.accessLevelFor(chatId);
    return switch (level) {
      TvVaultAccessLevel.hidden => TvAccessDecision.denied,
      TvVaultAccessLevel.open => TvAccessDecision.allowed,
      TvVaultAccessLevel.pinLocked => _pinLock.isVaultUnlocked(chatId)
          ? TvAccessDecision.allowed
          : TvAccessDecision.requiresPin,
    };
  }

  /// Returns `true` only when [generation] matches the latest policy and
  /// [chatId] is currently allowed. Used to discard stale async results.
  bool isResultStillValid({
    required int chatId,
    required int generation,
  }) {
    if (generation != _generation) return false;
    return evaluate(chatId) == TvAccessDecision.allowed;
  }

  /// Filters accessible vaults from Telegram by the TV policy (default-deny).
  List<T> filterAccessible<T>({
    required Iterable<T> accessible,
    required int Function(T item) chatIdOf,
  }) {
    final p = _policy;
    if (p == null) return <T>[];
    return accessible
        .where((item) => p.allowedVaultIds.contains(chatIdOf(item)))
        .toList();
  }

  /// Returns the vault to restore on launch after validating policy.
  int? resolveInitialVaultChatId({
    required int? lastActiveChatId,
    required Set<int> accessibleChatIds,
  }) {
    final p = _policy;
    if (p == null) return null;
    final validAllowed = p.allowedVaultIds.intersection(accessibleChatIds);
    if (validAllowed.isEmpty) return null;
    if (lastActiveChatId != null && validAllowed.contains(lastActiveChatId)) {
      return lastActiveChatId;
    }
    // Prefer an open vault over a PIN-locked vault as the initial fallback.
    for (final id in validAllowed) {
      if (p.accessLevelFor(id) == TvVaultAccessLevel.open) return id;
    }
    return validAllowed.first;
  }
}
