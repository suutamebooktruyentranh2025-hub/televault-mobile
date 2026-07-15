import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../utils/entry_name.dart';
import 'text_prompt_dialog.dart';

Future<String?> showTagNameDialog(
  BuildContext context, {
  required String title,
  String initial = '',
  String? hint,
}) {
  final settings = context.read<AppSettingsProvider>();
  return showTextPromptDialog(
    context,
    title: title,
    initial: initial,
    hint: hint ?? settings.t('tag_name_hint'),
    validator: (v) {
      if (v.isEmpty || v.contains(',')) {
        return settings.t('invalid_entry_name');
      }
      final errKey = validateVaultEntryName(v);
      return errKey == null ? null : settings.t(errKey);
    },
  );
}
