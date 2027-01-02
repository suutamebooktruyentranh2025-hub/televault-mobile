import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../providers/app_settings_provider.dart';
import '../../providers/tv_session_provider.dart';
import '../../widgets/tv/tv_focusable_card.dart';

/// Unpaired Android TV QR pairing screen (100% D-pad operable, zero secrets).
class TvPairingScreen extends StatefulWidget {
  const TvPairingScreen({super.key});

  @override
  State<TvPairingScreen> createState() => _TvPairingScreenState();
}

class _TvPairingScreenState extends State<TvPairingScreen> {
  Timer? _tickTimer;

  @override
  void initState() {
    super.initState();
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final tv = context.watch<TvSessionProvider>();
    final qr = tv.activeQr;
    final remaining = qr?.remainingSeconds() ?? 0;
    final expired = remaining <= 0;
    final incoming = tv.pendingPairingRequest;

    return Scaffold(
      backgroundColor: TvThemeColors.canvas,
      body: SafeArea(
        child: Stack(
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 960),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      // Left column: crisp QR card
                      Container(
                        width: 280,
                        height: 280,
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: qr == null || expired
                            ? Center(
                                child: Text(
                                  settings.t('tv_pairing_expired'),
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: TvThemeColors.canvas,
                                    fontSize: 18,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              )
                            : QrImageView(
                                data: qr.toQrString(),
                                version: QrVersions.auto,
                                backgroundColor: Colors.white,
                              ),
                      ),
                      const SizedBox(width: 48),
                      // Right column: instructions + actions
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              settings.t('tv_pairing_title'),
                              style: const TextStyle(
                                fontSize: 34,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              tv.tvName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 18,
                                color: TvThemeColors.primaryCta,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 18),
                            Text(
                              settings.t('tv_pairing_subtitle'),
                              style: const TextStyle(
                                fontSize: 18,
                                color: Colors.white,
                                height: 1.4,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              settings.t('tv_pairing_wifi_hint'),
                              style: const TextStyle(
                                fontSize: 15,
                                color: TvThemeColors.textMuted,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              expired
                                  ? settings.t('tv_pairing_expired')
                                  : settings
                                      .t('tv_pairing_expires_in')
                                      .replaceAll('{s}', '$remaining'),
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: expired
                                    ? TvThemeColors.danger
                                    : TvThemeColors.activePillText,
                              ),
                            ),
                            const SizedBox(height: 24),
                            TvFocusableCard(
                              autofocus: incoming == null,
                              onPressed: tv.regenerateQr,
                              backgroundColor: TvThemeColors.primaryCta,
                              borderRadius: BorderRadius.circular(10),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 26,
                                vertical: 14,
                              ),
                              child: Text(
                                settings.t('tv_pairing_regenerate'),
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: TvThemeColors.primaryCtaText,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (incoming != null)
              Container(
                color: Colors.black87,
                child: Center(
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 520),
                    padding: const EdgeInsets.all(32),
                    decoration: BoxDecoration(
                      color: TvThemeColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: TvThemeColors.activePillText),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          settings.t('tv_pairing_confirm_title'),
                          style: const TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          incoming.phoneName,
                          style: const TextStyle(
                            fontSize: 16,
                            color: TvThemeColors.primaryCta,
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          incoming.verificationCode,
                          style: const TextStyle(
                            fontSize: 44,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 10,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          settings.t('tv_pairing_confirm_body'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 15,
                            color: TvThemeColors.textMuted,
                          ),
                        ),
                        const SizedBox(height: 24),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            TvFocusableCard(
                              onPressed: tv.rejectPairingRequest,
                              backgroundColor: TvThemeColors.surface,
                              borderRadius: BorderRadius.circular(10),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 28,
                                vertical: 14,
                              ),
                              child: Text(
                                settings.t('tv_pairing_reject'),
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            const SizedBox(width: 20),
                            TvFocusableCard(
                              autofocus: true,
                              onPressed: tv.approvePairingRequest,
                              backgroundColor: TvThemeColors.primaryCta,
                              borderRadius: BorderRadius.circular(10),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 28,
                                vertical: 14,
                              ),
                              child: Text(
                                settings.t('tv_pairing_accept'),
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: TvThemeColors.primaryCtaText,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
