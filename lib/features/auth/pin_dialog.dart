import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass.dart';

/// Collects a 4-digit PIN in a glass dialog and returns it (or null if
/// dismissed). Used both to set a profile's PIN and to unlock it.
Future<String?> showPinDialog(
  BuildContext context, {
  required String title,
  String? subtitle,
}) {
  return showDialog<String>(
    context: context,
    barrierColor: Colors.black54,
    builder: (_) => _PinDialog(title: title, subtitle: subtitle),
  );
}

class _PinDialog extends StatefulWidget {
  const _PinDialog({required this.title, this.subtitle});
  final String title;
  final String? subtitle;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_controller.text.length < 4) return;
    Navigator.of(context).pop(_controller.text);
  }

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
                obscureText: true,
                keyboardType: TextInputType.number,
                textAlign: TextAlign.center,
                maxLength: 4,
                onChanged: (v) {
                  if (v.length == 4) _submit();
                },
                onSubmitted: (_) => _submit(),
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: const TextStyle(
                  color: VixeoColors.textPrimary,
                  fontSize: 32,
                  letterSpacing: 16,
                  fontWeight: FontWeight.w700,
                ),
                decoration: InputDecoration(
                  counterText: '',
                  hintText: '••••',
                  hintStyle: const TextStyle(
                    color: VixeoColors.textMuted,
                    letterSpacing: 16,
                  ),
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
                label: 'Confirm',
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
