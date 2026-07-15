import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';

/// Displays a modal text input dialog whose [TextEditingController] is
/// safely disposed in widget state teardown after closing animations finish.
Future<String?> showTextPromptDialog(
  BuildContext context, {
  required String title,
  String initial = '',
  String? hint,
  String? Function(String value)? validator,
}) {
  return showDialog<String>(
    context: context,
    builder: (ctx) => _TextPromptDialog(
      title: title,
      initial: initial,
      hint: hint,
      validator: validator,
    ),
  );
}

class _TextPromptDialog extends StatefulWidget {
  final String title;
  final String initial;
  final String? hint;
  final String? Function(String value)? validator;

  const _TextPromptDialog({
    required this.title,
    required this.initial,
    this.hint,
    this.validator,
  });

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initial);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    final err = widget.validator?.call(trimmed);
    if (err != null) {
      setState(() => _errorText = err);
      return;
    }
    Navigator.pop(context, trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSettingsProvider>().labels;
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(
          hintText: widget.hint,
          errorText: _errorText,
          border: const OutlineInputBorder(),
        ),
        onChanged: (_) {
          if (_errorText != null) setState(() => _errorText = null);
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s['action_cancel']!),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(s['action_ok']!),
        ),
      ],
    );
  }
}
