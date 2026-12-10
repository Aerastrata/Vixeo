import 'package:flutter/material.dart';

import '../../core/motion.dart';
import '../../core/theme/app_theme.dart';
import '../auth/avatars.dart';
import 'settings_model.dart';

/// The focus fill and the ink that goes on it, now shared app-wide — see
/// [VixeoColors.focusFill] for why white is the one treatment that reads from
/// a sofa. Kept as short local names because this file says them constantly.
const Color kOnLight = VixeoColors.onFocus;
const Color kOnLightMuted = VixeoColors.onFocusMuted;
const Color kFocusFill = VixeoColors.focusFill;

/// Geometry, measured off HBO Max's settings page on a 1920x1080 panel
/// (2026-09-15): the tab column is 385 wide on an 88px pitch with an 80px pill,
/// and the content card starts 90px to its right.
const double kTabColumnWidth = 385;
const double kTabPitch = 88;
const double kTabHeight = 80;
const double kColumnGap = 90;

/// The one content gutter the whole app lines up on.
const double kGutter = 148;

/// A tab in the left-hand list. Three states, and only one of them is white:
/// the brightest thing on screen is always where the remote is, whether that's
/// here or over in the panel.
class SettingsTab extends StatelessWidget {
  const SettingsTab({
    super.key,
    required this.label,
    required this.selected,
    required this.focused,
    required this.onTap,
  });

  final String label;

  /// This tab's content is the one on the right.
  final bool selected;

  /// ...and the remote is on the tab column, not in the panel.
  final bool focused;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color fill = focused
        ? kFocusFill
        : selected
        ? VixeoSpace.glassFillStrong
        : Colors.transparent;
    final Color ink = focused
        ? kOnLight
        : selected
        ? VixeoColors.textPrimary
        : VixeoColors.textSecondary;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: SizedBox(
          height: kTabPitch,
          child: Align(
            alignment: Alignment.centerLeft,
            child: AnimatedContainer(
              duration: VixeoMotion.step,
              curve: VixeoMotion.glide,
              height: kTabHeight,
              width: kTabColumnWidth,
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(horizontal: 25),
              decoration: BoxDecoration(
                color: fill,
                borderRadius: BorderRadius.circular(10),
              ),
              child: AnimatedDefaultTextStyle(
                duration: VixeoMotion.step,
                style: TextStyle(
                  color: ink,
                  fontSize: 28,
                  fontWeight: selected || focused
                      ? FontWeight.w700
                      : FontWeight.w400,
                ),
                child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The card every group and fact table sits in: a diagonal wash that is
/// brightest at the top-left, so a column of them reads as lit from one corner
/// rather than as a stack of flat panels.
class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(VixeoSpace.cardRadius),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0x26FFFFFF), Color(0x0DFFFFFF)],
          ),
        ),
        child: child,
      ),
    );
  }
}

/// The hairline between two rows of a card. Inset, so it reads as separating
/// the copy rather than cutting the card in half.
class SettingsDivider extends StatelessWidget {
  const SettingsDivider({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 1,
      margin: const EdgeInsets.symmetric(horizontal: 16),
      color: const Color(0x1FFFFFFF),
    );
  }
}

/// One line in a card. The focus fill is full-bleed to the card's edges (the
/// divider is not), which is what makes a focused row read as a slab rather
/// than as a button floating inside the card.
class SettingsRowView extends StatelessWidget {
  const SettingsRowView({
    super.key,
    required this.row,
    required this.focused,
    required this.onTap,
  });

  final SettingsRow row;
  final bool focused;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final primary = row is SettingsAction &&
        (row as SettingsAction).emphasis == SettingsEmphasis.primary;
    final ink = focused ? kOnLight : VixeoColors.textPrimary;
    final sub = focused ? kOnLightMuted : VixeoColors.textSecondary;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: VixeoMotion.step,
          curve: VixeoMotion.glide,
          color: focused ? kFocusFill : Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 42, vertical: 24),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      row.title,
                      style: TextStyle(
                        color: ink,
                        fontSize: primary ? 28 : 26,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (row.subtitle != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        row.subtitle!,
                        style: TextStyle(
                          color: sub,
                          fontSize: 20,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 24),
              _trailing(ink, sub),
            ],
          ),
        ),
      ),
    );
  }

  Widget _trailing(Color ink, Color sub) {
    return switch (row) {
      SettingsToggle(:final value) => SettingsSwitch(value: value),
      SettingsChoice(:final options, :final index) => SettingsStepper(
        text: options.isEmpty
            ? '—'
            : options[index.clamp(0, options.length - 1)],
        ink: ink,
        muted: sub,
      ),
      SettingsAction(:final value, :final emphasis) =>
        emphasis == SettingsEmphasis.primary
            ? Icon(Icons.arrow_forward_rounded, color: ink, size: 28)
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (value != null)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 360),
                      child: Text(
                        value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          color: sub,
                          fontSize: 22,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  const SizedBox(width: 10),
                  Icon(Icons.chevron_right_rounded, color: sub, size: 28),
                ],
              ),
    };
  }
}

/// The on/off pill. Drawn rather than using Material's [Switch] so it keeps the
/// same size and the same brand cyan whether it sits on the dark card or on the
/// white focus fill — the Material one restyles itself against the theme.
class SettingsSwitch extends StatelessWidget {
  const SettingsSwitch({super.key, required this.value});
  final bool value;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: VixeoMotion.fast,
      curve: Curves.easeOut,
      width: 62,
      height: 32,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: value ? VixeoColors.auroraStart : const Color(0xFF6F7690),
        borderRadius: BorderRadius.circular(VixeoSpace.pill),
      ),
      child: AnimatedAlign(
        duration: VixeoMotion.fast,
        curve: Curves.easeOut,
        alignment: value ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          width: 26,
          height: 26,
          decoration: const BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
          ),
          child: value
              ? Icon(
                  Icons.check_rounded,
                  size: 18,
                  color: VixeoColors.auroraStart,
                )
              : null,
        ),
      ),
    );
  }
}

/// ‹ value › — the left/right affordance for a [SettingsChoice].
class SettingsStepper extends StatelessWidget {
  const SettingsStepper({
    super.key,
    required this.text,
    required this.ink,
    required this.muted,
  });

  final String text;
  final Color ink;
  final Color muted;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.chevron_left_rounded, color: muted, size: 28),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 168),
          child: Text(
            text,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: ink,
              fontSize: 22,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Icon(Icons.chevron_right_rounded, color: muted, size: 28),
      ],
    );
  }
}

/// A label → value table, for Info and the legal addresses. The label column is
/// fixed so every value starts at the same x down the card.
class SettingsFactsView extends StatelessWidget {
  const SettingsFactsView({super.key, required this.block});
  final SettingsFacts block;

  @override
  Widget build(BuildContext context) {
    return SettingsCard(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 42, vertical: 34),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (block.lead != null) ...[
              Text(
                block.lead!,
                style: const TextStyle(
                  color: VixeoColors.textSecondary,
                  fontSize: 21,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 20),
            ],
            for (final fact in block.facts)
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 330,
                      child: Text(
                        fact.label,
                        style: const TextStyle(
                          color: VixeoColors.textPrimary,
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        fact.value,
                        style: const TextStyle(
                          color: VixeoColors.textSecondary,
                          fontSize: 22,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (block.tail != null) ...[
              const SizedBox(height: 8),
              Text(
                block.tail!,
                style: const TextStyle(
                  color: VixeoColors.textSecondary,
                  fontSize: 21,
                  height: 1.4,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The account header: who is signed in, with the avatar they picked.
class SettingsIdentityView extends StatelessWidget {
  const SettingsIdentityView({super.key, required this.block});
  final SettingsIdentity block;

  @override
  Widget build(BuildContext context) {
    return SettingsCard(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 42, vertical: 32),
        child: Row(
          children: [
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                color: VixeoColors.surfaceHigh,
              ),
              clipBehavior: Clip.antiAlias,
              child: ProfileAvatar(
                serverUrl: block.serverUrl,
                userId: block.userId,
              ),
            ),
            const SizedBox(width: 26),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    block.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: VixeoColors.textPrimary,
                      fontSize: 34,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    block.detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: VixeoColors.textSecondary,
                      fontSize: 21,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
