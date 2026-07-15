import 'package:flutter/material.dart';

enum AppWindowClass { compact, medium, expanded }

/// Responsive window breakpoints aligned with HomeShell's 600dp / 840dp cutoffs.
final class AppBreakpoints {
  const AppBreakpoints._();

  static AppWindowClass classOf(BuildContext context) {
    final double width = MediaQuery.sizeOf(context).width;
    if (width < 600) return AppWindowClass.compact;
    if (width < 840) return AppWindowClass.medium;
    return AppWindowClass.expanded;
  }

  static bool isCompact(BuildContext context) =>
      classOf(context) == AppWindowClass.compact;

  static bool isWide(BuildContext context) =>
      classOf(context) == AppWindowClass.expanded;

  static double contentMaxWidth(BuildContext context) =>
      switch (classOf(context)) {
        AppWindowClass.compact => double.infinity,
        AppWindowClass.medium => 720,
        AppWindowClass.expanded => 960,
      };

  static double horizontalInset(BuildContext context) =>
      switch (classOf(context)) {
        AppWindowClass.compact => 16,
        AppWindowClass.medium => 20,
        AppWindowClass.expanded => 24,
      };

  static EdgeInsets pagePadding(BuildContext context) =>
      switch (classOf(context)) {
        AppWindowClass.compact => const EdgeInsets.all(16),
        AppWindowClass.medium => const EdgeInsets.all(20),
        AppWindowClass.expanded => const EdgeInsets.all(24),
      };
}
