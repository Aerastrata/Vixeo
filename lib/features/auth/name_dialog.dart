import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass.dart';

/// Collects a cosmetic display name in a glass dialog and returns it (or null if
/// dismissed). Submitting an empty field returns an empty string, which the
/// caller treats as "clear the override and fall back to the Jellyfin username".
Future<String?> showNameDialog(
  BuildContext context, {
  required String title,
  String? subtitle,
  String initial = '',
}) {
  return showDialog<String>(
    context: context,
    barrierColor: Colors.black54,
    builder: (_) =>
        _NameDialog(title: title, subtitle: subtitle, initial: initial),
  );
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.title, this.subtitle, this.initial = ''});
  final String title;
  final String? subtitle;
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.of(context).pop(_controller.text.trim());

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      alignment: const Alignment(0, -0.5),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: GlassPanel(
          strong: true,
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (widget.subtitle != null) ...[
                const SizedBox(height: 8),
                Text(
                  widget.subtitle!,
                  style: const TextStyle(
                    color: VixeoColors.textSecondary,
                    fontSize: 17,
                  ),
                ),
              ],
              const SizedBox(height: 20),
              TvTextField(
                controller: _controller,
                autofocus: true,
                textAlign: TextAlign.center,
                maxLength: 24,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                style: const TextStyle(
                  color: VixeoColors.textPrimary,
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                ),
                decoration: InputDecoration(
                  counterText: '',
                  hintText: 'Your name',
                  hintStyle: const TextStyle(color: VixeoColors.textMuted),
                  filled: true,
                  fillColor: VixeoSpace.glassFill,
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: VixeoSpace.glassBorder),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(
                      color: VixeoColors.auroraMid,
                      width: 1.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 22),
              AuroraButton(
                label: 'Save',
                expand: true,
                focusable: true,
                onPressed: _submit,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
