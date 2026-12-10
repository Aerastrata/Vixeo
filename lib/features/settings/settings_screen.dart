import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/motion.dart';
import '../../core/theme/app_theme.dart';
import '../../core/util/back_gate.dart';
import '../../core/widgets/glass.dart';
import '../../services/device_info_service.dart';
import '../auth/auth_controller.dart';
import '../auth/avatars.dart';
import '../auth/name_dialog.dart';
import '../auth/pin_dialog.dart';
import '../auth/profile_settings.dart';
import '../playback/playback_prefs.dart';
import 'api_keys_controller.dart';
import 'appearance_prefs.dart';
import 'discovery_prefs.dart';
import 'document_screen.dart';
import 'languages.dart';
import 'seerr_controller.dart';
import 'settings_dialogs.dart';
import 'settings_model.dart';
import 'settings_widgets.dart';

/// Settings, laid out the way the big streaming apps lay it out: the page title,
/// a tall list of tabs down the left, and the selected tab's content in a column
/// of cards to its right. Nothing navigates away — picking a tab swaps the
/// right-hand column, so the whole of Settings is one screen with one back-out.
///
/// Every tab is declared as a list of [SettingsBlock]s (see settings_model.dart)
/// rather than as its own widget tree, so all seven share one renderer, one
/// focus walker and one scroll policy.
///
/// The remote has two columns to move between: Left/Right cross between the tab
/// list and the panel, Up/Down walk whichever one holds the cursor, and Left
/// from the tab list hands focus to the shell's nav rail as every other tab
/// does. Exactly one thing on screen is ever white — wherever the cursor is.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key, this.openNavRail, this.contentFocus});

  /// Requests keyboard focus (and thus opens) the app shell's side nav rail.
  final VoidCallback? openNavRail;

  /// Shell-owned focus node for this tab's content.
  final FocusNode? contentFocus;

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

enum _Tab {
  playback('Playback'),
  appearance('Appearance'),
  account('Account'),
  discovery('Discovery'),
  accessibility('Accessibility'),
  legal('Privacy & Legal'),
  info('Info'),
  signOut('Sign Out');

  const _Tab(this.label);
  final String label;
}

/// Marks the cursor as being on the tab list rather than in the panel.
const int _onTabs = -1;

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final FocusNode _ownFocus = FocusNode(debugLabel: 'SettingsContent');
  FocusNode get _focus => widget.contentFocus ?? _ownFocus;

  final ScrollController _scroll = ScrollController();

  /// One key per focusable row of the current tab, for [Scrollable.ensureVisible].
  final List<GlobalKey> _stopKeys = [];

  _Tab _tab = _Tab.playback;

  /// [_onTabs], or an index into the current tab's focus stops.
  int _stop = _onTabs;

  /// The stops of the tab currently built, kept so the key handler can act on
  /// the same list the last build rendered.
  List<SettingsRow> _stops = const [];

  @override
  void dispose() {
    _ownFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------- movement

  void _selectTab(_Tab tab) {
    if (tab == _tab) return;
    setState(() {
      _tab = tab;
      _stop = _onTabs;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _enterPanel() {
    if (_stops.isEmpty) return;
    setState(() => _stop = 0);
    _reveal(0, down: false);
  }

  void _moveStop(int delta) {
    final next = _stop + delta;
    if (next < 0) {
      // Up off the top of the panel goes back to the tab list, the same place
      // Left goes. A remote should not have one way out of a column.
      setState(() => _stop = _onTabs);
      return;
    }
    if (next >= _stops.length) return;
    setState(() => _stop = next);
    _reveal(next, down: delta > 0);
  }

  /// Bring stop [i] into view. `keepVisibleAtEnd`/`AtStart` rather than an
  /// alignment: centring each stop re-scrolls the page on every press even when
  /// the next row is already in plain sight. Row 0 is the exception — it scrolls
  /// fully to the top, because the heading above the first card is part of what
  /// the user is walking back up to.
  void _reveal(int i, {required bool down}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (i == 0) {
        if (_scroll.hasClients) {
          _scroll.animateTo(
            0,
            duration: VixeoMotion.rowStep,
            curve: VixeoMotion.glide,
          );
        }
        return;
      }
      final ctx = i < _stopKeys.length ? _stopKeys[i].currentContext : null;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        duration: VixeoMotion.rowStep,
        curve: VixeoMotion.glide,
        alignmentPolicy: down
            ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
            : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      );
    });
  }

  void _activate() {
    if (_stop == _onTabs) {
      _enterPanel();
      return;
    }
    final row = _stops[_stop];
    switch (row) {
      case SettingsToggle(:final onToggle):
        onToggle();
      case SettingsChoice(:final options, :final index, :final onChanged):
        if (options.isNotEmpty) onChanged((index + 1) % options.length);
      case SettingsAction(:final onPressed):
        onPressed();
    }
  }

  /// Left/Right on a value row. Only [SettingsChoice] answers, and only when
  /// there is somewhere to go — returning false at either end is what lets a
  /// Left on the first option fall through to "leave the panel".
  ///
  /// It used to wrap, which meant Left *always* answered and a choice row was a
  /// place the cursor could not walk out of sideways: the press stepped the
  /// value instead, silently changing a setting on the way past. Select still
  /// cycles with a wrap, so every option is reachable from the middle button.
  bool _adjust(int delta) {
    if (_stop == _onTabs) return false;
    final row = _stops[_stop];
    if (row is! SettingsChoice || row.options.isEmpty) return false;
    final next = (row.index + delta).clamp(0, row.options.length - 1);
    if (next == row.index) return false;
    row.onChanged(next);
    return true;
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.backspace ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack) {
      // Only ours while the cursor is inside the panel: Back then steps back out
      // to the tab list. On the tab list it belongs to the shell, which opens
      // the menu. Claim it either way we consume it, or the duplicate delivery
      // (see [BackGate]) acts a second time.
      if (_stop == _onTabs) return KeyEventResult.ignored;
      if (BackGate.claim()) setState(() => _stop = _onTabs);
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowDown) {
      if (_stop == _onTabs) {
        final next = _Tab.values[(_tab.index + 1) % _Tab.values.length];
        _selectTab(next);
      } else {
        _moveStop(1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_stop == _onTabs) {
        final prev = _Tab
            .values[(_tab.index - 1 + _Tab.values.length) % _Tab.values.length];
        _selectTab(prev);
      } else {
        _moveStop(-1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (_stop == _onTabs) {
        _enterPanel();
      } else {
        _adjust(1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (_stop == _onTabs) {
        widget.openNavRail?.call();
      } else if (!_adjust(-1)) {
        setState(() => _stop = _onTabs);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      _activate();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ------------------------------------------------------------------- panes

  /// The active profile's `(serverUrl, userId)`, or nulls before sign-in has
  /// settled. Everything on the Account tab is keyed by this pair.
  (String?, String?) get _who {
    final auth = ref.read(authControllerProvider);
    for (final p in auth.profiles) {
      if (p.username == auth.activeUsername) return (auth.serverUrl, p.userId);
    }
    return (auth.serverUrl, null);
  }

  List<SettingsBlock> _blocksFor(_Tab tab) => switch (tab) {
    _Tab.playback => _playbackBlocks(),
    _Tab.appearance => _appearanceBlocks(),
    _Tab.account => _accountBlocks(),
    _Tab.discovery => _discoveryBlocks(),
    _Tab.accessibility => _accessibilityBlocks(),
    _Tab.legal => _legalBlocks(),
    _Tab.info => _infoBlocks(),
    _Tab.signOut => _signOutBlocks(),
  };

  List<SettingsBlock> _playbackBlocks() {
    final prefs = ref.watch(playbackPrefsProvider);
    final store = ref.read(playbackPrefsProvider.notifier);
    return [
      const SettingsHeading('Browse'),
      SettingsGroup([
        SettingsToggle(
          title: 'Autoplay Previews',
          subtitle: 'Play a preview on its own while you browse',
          value: prefs.autoPlayPreviews,
          onToggle: () => store.update(
            prefs.copyWith(autoPlayPreviews: !prefs.autoPlayPreviews),
          ),
        ),
        SettingsToggle(
          title: 'Preview Audio',
          subtitle: 'Let a preview play with sound rather than muted',
          value: prefs.previewAudio,
          onToggle: () =>
              store.update(prefs.copyWith(previewAudio: !prefs.previewAudio)),
        ),
      ]),
      const SettingsNote(
        'Both are remembered, but nothing reads them yet — the spotlight and '
        'preview panes are still artwork only. Trailers play from the Trailer '
        "button on a title's page.",
      ),
      const SettingsHeading('Video Player'),
      SettingsGroup([
        SettingsToggle(
          title: 'Autoplay Next Episode',
          subtitle: 'Roll into the next episode when one ends',
          value: prefs.autoPlayNext,
          onToggle: () =>
              store.update(prefs.copyWith(autoPlayNext: !prefs.autoPlayNext)),
        ),
        SettingsToggle(
          title: 'Auto Skip Intro',
          subtitle: 'Skip the intro without waiting to be asked',
          value: prefs.autoSkipIntro,
          onToggle: () =>
              store.update(prefs.copyWith(autoSkipIntro: !prefs.autoSkipIntro)),
        ),
        SettingsChoice(
          title: 'Countdown',
          subtitle: 'How long Skip Intro fills before it skips on its own',
          options: [for (final s in PlaybackPrefs.secondsOptions) '$s seconds'],
          index: PlaybackPrefs.secondsOptions.indexOf(prefs.promptSeconds),
          onChanged: (i) => store.update(
            prefs.copyWith(promptSeconds: PlaybackPrefs.secondsOptions[i]),
          ),
        ),
      ]),
      const SettingsNote(
        'Press a button to go immediately, or Watch Credits to stay put. Intro '
        'markers come from the Jellyfin server: without a segment provider '
        'there is nothing to skip, and Next Episode falls back to the closing '
        'minute.',
      ),
    ];
  }

  List<SettingsBlock> _appearanceBlocks() {
    final layout = ref.watch(appearancePrefsProvider).detailLayout;
    final store = ref.read(appearancePrefsProvider.notifier);
    return [
      const SettingsHeading("A Title's Page"),
      SettingsGroup([
        SettingsChoice(
          title: 'Layout',
          subtitle: 'How a film or show arranges its page',
          options: [for (final l in DetailLayout.values) l.label],
          index: layout.index,
          onChanged: (i) => store.setDetailLayout(DetailLayout.values[i]),
        ),
      ]),
      SettingsNote(layout.blurb),
      const SettingsNote(
        'Both are kept — the buttons, the wheels and the way the remote moves '
        'are the same in either, only the arrangement changes. Nothing is '
        'reloaded: pick one and the next page you open wears it.',
      ),
    ];
  }

  List<SettingsBlock> _accountBlocks() {
    final auth = ref.watch(authControllerProvider);
    final settings = ref.watch(profileSettingsProvider);
    final store = ref.read(profileSettingsProvider.notifier);
    final (serverUrl, userId) = _who;
    final username = auth.activeUsername ?? '—';
    final name = displayNameFor(settings, serverUrl, userId, username);
    final profile = (serverUrl != null && userId != null)
        ? store.settingsFor(serverUrl, userId)
        : const ProfileSettings();
    final canEdit = serverUrl != null && userId != null;

    return [
      SettingsIdentity(
        name: name,
        detail: [
          username,
          if (serverUrl != null && serverUrl.isNotEmpty) serverUrl,
        ].join('  ·  '),
        serverUrl: serverUrl,
        userId: userId,
      ),
      SettingsGroup([
        SettingsAction(
          title: 'Display Name',
          subtitle: 'Shown in Vixeo only — your Jellyfin account is unchanged',
          value: name,
          onPressed: canEdit
              ? () => _changeName(serverUrl, userId, username)
              : () {},
        ),
        SettingsAction(
          title: 'Profile Picture',
          subtitle: 'Pick a different avatar for this profile',
          value: 'Change',
          onPressed: canEdit
              ? () => showDialog<void>(
                  context: context,
                  barrierColor: Colors.black54,
                  builder: (_) =>
                      AvatarPickerSheet(serverUrl: serverUrl, userId: userId),
                )
              : () {},
        ),
      ]),
      const SettingsHeading('Profile Lock'),
      SettingsGroup([
        SettingsAction(
          title: 'PIN',
          subtitle: profile.hasPin
              ? 'Required to enter this profile · Select removes it'
              : 'Ask for four digits before this profile opens',
          value: profile.hasPin ? 'On' : 'Off',
          onPressed: canEdit
              ? () => _togglePin(serverUrl, userId, name)
              : () {},
        ),
        if (profile.hasPin)
          SettingsAction(
            title: 'Reset PIN',
            subtitle: 'Choose new digits without turning the lock off',
            value: 'Change',
            onPressed: canEdit ? () => _setPin(serverUrl, userId, name) : () {},
          ),
      ]),
      const SettingsNote(
        'The PIN keeps a profile out of sight on a shared television. It is '
        'stored on this device and is not a security control.',
      ),
      const SettingsHeading('Connection'),
      SettingsGroup([
        SettingsAction(
          title: 'Switch Profile',
          subtitle: 'Back to the profile grid, keeping every saved session',
          onPressed: () =>
              ref.read(authControllerProvider.notifier).switchProfile(),
        ),
        SettingsAction(
          title: 'Change Server',
          subtitle: 'Point Vixeo at a different Jellyfin server',
          onPressed: () =>
              ref.read(authControllerProvider.notifier).changeServer(),
        ),
      ]),
    ];
  }

  List<SettingsBlock> _discoveryBlocks() {
    final seerr = ref.watch(seerrConfigProvider);
    final keys = ref.watch(apiKeysProvider);
    final discovery = ref.watch(discoveryPrefsProvider);
    return [
      const SettingsHeading('Discover'),
      SettingsGroup([
        SettingsAction(
          title: 'Seerr Server',
          subtitle: 'Browse and request titles your library does not have yet',
          value: seerr.isConfigured ? 'Connected' : 'Not set up',
          onPressed: () => showSeerrDialog(context),
        ),
        SettingsToggle(
          title: 'Hide the Discover Tab',
          subtitle: 'Drop Discover from the menu on this device',
          value: discovery.hideTab,
          onToggle: () => ref
              .read(discoveryPrefsProvider.notifier)
              .setHideTab(!discovery.hideTab),
        ),
      ]),
      const SettingsHeading('Artwork'),
      SettingsGroup([
        SettingsAction(
          title: 'Personal TMDB Key',
          subtitle: 'Look up title logos through your own account',
          value: keys.isPersonalTmdb
              ? 'In use'
              : keys.hasTmdb
              ? 'Using the built-in key'
              : 'Not set',
          onPressed: () => showTmdbDialog(context),
        ),
      ]),
      const SettingsNote(
        'TMDB supplies the title logos and the artwork behind anything Vixeo '
        'shows that your own server does not hold. A key is only needed for the '
        'lookup — the images themselves load without one.',
      ),
      const SettingsAttribution(
        lead: 'Powered by',
        name: 'TMDB',
        note:
            'This product uses the TMDB API but is not endorsed or certified '
            'by TMDB.',
      ),
    ];
  }

  List<SettingsBlock> _accessibilityBlocks() {
    final prefs = ref.watch(playbackPrefsProvider);
    final store = ref.read(playbackPrefsProvider.notifier);
    return [
      const SettingsHeading('Languages'),
      SettingsGroup([
        SettingsChoice(
          title: 'Audio Language',
          subtitle: 'Opened on when a title carries more than one soundtrack',
          options: languageOptions('Original'),
          index: languageIndex(prefs.audioLanguage),
          onChanged: (i) =>
              store.update(prefs.copyWith(audioLanguage: languageCodeAt(i))),
        ),
        SettingsChoice(
          title: 'Subtitles',
          subtitle: 'Turned on automatically when this language is available',
          options: languageOptions('Off'),
          index: languageIndex(prefs.subtitleLanguage),
          onChanged: (i) =>
              store.update(prefs.copyWith(subtitleLanguage: languageCodeAt(i))),
        ),
      ]),
      const SettingsHeading('Anime'),
      SettingsGroup([
        SettingsChoice(
          title: 'Anime Audio',
          subtitle:
              'Original keeps the Japanese track; a language picks its dub',
          options: ruleOptions('Original'),
          index: ruleIndex(prefs.anime.audio, LanguageRule.original),
          onChanged: (i) => store.update(
            prefs.copyWith(
              anime: prefs.anime.copyWith(
                audio: ruleValueAt(i, LanguageRule.original),
              ),
            ),
          ),
        ),
        SettingsChoice(
          title: 'Anime Subtitles',
          subtitle: 'Off turns subtitles off even if the file opens with them',
          options: ruleOptions('Off'),
          index: ruleIndex(prefs.anime.subtitle, LanguageRule.off),
          onChanged: (i) => store.update(
            prefs.copyWith(
              anime: prefs.anime.copyWith(
                subtitle: ruleValueAt(i, LanguageRule.off),
              ),
            ),
          ),
        ),
      ]),
      const SettingsHeading('Foreign Language'),
      SettingsGroup([
        SettingsChoice(
          title: 'Foreign Audio',
          subtitle: 'For films and shows not originally in your audio language',
          options: ruleOptions('Original'),
          index: ruleIndex(prefs.foreign.audio, LanguageRule.original),
          onChanged: (i) => store.update(
            prefs.copyWith(
              foreign: prefs.foreign.copyWith(
                audio: ruleValueAt(i, LanguageRule.original),
              ),
            ),
          ),
        ),
        SettingsChoice(
          title: 'Foreign Subtitles',
          subtitle: 'Used alongside the audio choice above',
          options: ruleOptions('Off'),
          index: ruleIndex(prefs.foreign.subtitle, LanguageRule.off),
          onChanged: (i) => store.update(
            prefs.copyWith(
              foreign: prefs.foreign.copyWith(
                subtitle: ruleValueAt(i, LanguageRule.off),
              ),
            ),
          ),
        ),
      ]),
      const SettingsNote(
        'Anime is anything in the Anime genre. Foreign means the title\'s '
        'original language (from TMDB, or the first audio track) differs from '
        'your Audio Language, or English when that is Original. '
        'Same as Default falls back to the choices at the top. '
        'These pick a track when playback starts. A title that has no matching '
        'track opens the way it always did, and the player\'s own audio and '
        'subtitle buttons still override the choice for that sitting.',
      ),
    ];
  }

  List<SettingsBlock> _legalBlocks() {
    return [
      const SettingsHeading('Documents'),
      SettingsGroup([
        SettingsAction(
          title: 'Privacy Policy',
          subtitle: 'What is kept on this device, and where anything is sent',
          value: 'Read',
          onPressed: () => Navigator.of(context).push(
            DocumentScreen.route(
              title: 'Privacy Policy',
              asset: 'assets/legal/privacy.txt',
            ),
          ),
        ),
        SettingsAction(
          title: 'GNU General Public License v3',
          subtitle: 'The licence Vixeo is released under, in full',
          value: 'Read',
          onPressed: () => Navigator.of(context).push(
            DocumentScreen.route(
              title: 'GNU General Public License',
              asset: 'assets/legal/gpl-3.0.txt',
            ),
          ),
        ),
      ]),
      const SettingsNote(
        'Vixeo is free software: you may use, study, share and change it under '
        'the terms of the GPL, version 3 or later. It comes with no warranty. '
        'Vixeo is a client for Jellyfin and is not affiliated with the Jellyfin '
        'project.',
      ),
    ];
  }

  List<SettingsBlock> _infoBlocks() {
    final auth = ref.watch(authControllerProvider);
    final info = ref.watch(deviceInfoProvider).asData?.value;
    final facts = <SettingsFact>[];

    void add(String label, String? value) {
      final v = value?.trim();
      if (v != null && v.isNotEmpty) facts.add(SettingsFact(label, v));
    }

    if (info != null) {
      add('Device Brand', info.brand);
      add('Device Manufacturer', info.manufacturer);
      add('Device Model', info.modelLine);
      add('Device OS', info.osLine);
      add('Display', info.displayLine);
      add(
        'App Version',
        info.appBuild == null
            ? info.appVersion
            : '${info.appVersion} (build ${info.appBuild})',
      );
    }
    add('Server', auth.serverUrl);
    add('Signed In As', auth.activeUsername);

    return [
      const SettingsHeading('This Device'),
      SettingsFacts(
        facts,
        lead: facts.isEmpty ? 'Reading the device…' : null,
        tail:
            'Display shows the mode the panel is in right now. Vixeo pins the '
            'browsing UI to the highest refresh rate the panel offers and drops '
            'to the content rate only while a video is playing.',
      ),
    ];
  }

  List<SettingsBlock> _signOutBlocks() {
    final settings = ref.watch(profileSettingsProvider);
    final auth = ref.watch(authControllerProvider);
    final (serverUrl, userId) = _who;
    final name = displayNameFor(
      settings,
      serverUrl,
      userId,
      auth.activeUsername ?? 'this profile',
    );
    return [
      const SettingsPrompt('Are you sure you want to sign out?'),
      SettingsGroup([
        SettingsAction(
          title: 'Yes, Sign Out',
          subtitle:
              'Forgets this device\'s saved session for $name. You will need '
              'the password again next time.',
          emphasis: SettingsEmphasis.primary,
          onPressed: _signOut,
        ),
      ]),
    ];
  }

  // ----------------------------------------------------------------- actions

  Future<void> _changeName(
    String serverUrl,
    String userId,
    String username,
  ) async {
    final store = ref.read(profileSettingsProvider.notifier);
    final current = store.settingsFor(serverUrl, userId);
    final entered = await showNameDialog(
      context,
      title: 'Display name',
      subtitle: 'Shown in Vixeo only — your Jellyfin account is unchanged.',
      initial: current.displayName ?? username,
    );
    if (entered == null) return;
    await store.setDisplayName(serverUrl, userId, entered);
  }

  Future<void> _togglePin(String serverUrl, String userId, String name) async {
    final store = ref.read(profileSettingsProvider.notifier);
    if (store.settingsFor(serverUrl, userId).hasPin) {
      await store.setPin(serverUrl, userId, null);
      return;
    }
    await _setPin(serverUrl, userId, name);
  }

  Future<void> _setPin(String serverUrl, String userId, String name) async {
    final pin = await showPinDialog(
      context,
      title: 'Set a PIN',
      subtitle: 'Required to enter $name.',
    );
    if (pin == null || pin.length != 4) return;
    await ref
        .read(profileSettingsProvider.notifier)
        .setPin(serverUrl, userId, pin);
  }

  Future<void> _signOut() async {
    final notifier = ref.read(authControllerProvider.notifier);
    final (_, userId) = _who;
    // removeAccount drops the saved session and re-lists the server's profiles,
    // which is what takes the app back to the profile grid. With no user id to
    // forget there is nothing to remove — fall back to leaving the profile.
    if (userId != null) {
      await notifier.removeAccount(userId);
    } else {
      await notifier.switchProfile();
    }
  }

  // ------------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final blocks = _blocksFor(_tab);
    _stops = [for (final b in blocks) ...b.stops];
    // Keys are per *position*, not per row, so they survive a row's value
    // changing under the cursor. Only one tab is mounted at a time, so reusing
    // them across tabs can't collide.
    while (_stopKeys.length < _stops.length) {
      _stopKeys.add(GlobalKey());
    }
    // A tab whose row count shrank (the PIN reset row appearing and going)
    // must not leave the cursor past the end.
    if (_stop >= _stops.length) {
      _stop = _stops.isEmpty ? _onTabs : _stops.length - 1;
    }

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(
            left: kGutter,
            right: kGutter,
            top: 66,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Settings',
                style: TextStyle(
                  color: VixeoColors.textPrimary,
                  fontSize: 48,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 44),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: kTabColumnWidth,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final tab in _Tab.values)
                            SettingsTab(
                              label: tab.label,
                              selected: tab == _tab,
                              focused: tab == _tab && _stop == _onTabs,
                              onTap: () {
                                _selectTab(tab);
                                setState(() => _stop = _onTabs);
                              },
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: kColumnGap),
                    Expanded(child: _panel(blocks)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The right-hand column. Its own [ScrollController] rather than the page's:
  /// the tab list never scrolls, and only the panel is long enough to need to.
  Widget _panel(List<SettingsBlock> blocks) {
    final children = <Widget>[];
    var stop = 0;
    for (var i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      if (block is SettingsHeading && i > 0) {
        children.add(const SizedBox(height: 12));
      }
      children.add(_blockView(block, stop));
      stop += block.stops.length;
      if (i != blocks.length - 1) {
        children.add(SizedBox(height: block is SettingsHeading ? 14 : 22));
      }
    }

    return ScrollConfiguration(
      // No overscroll glow: the panel is driven by a d-pad, and the glow fires
      // on every press that lands on the last row.
      behavior: const _NoGlow(),
      child: SingleChildScrollView(
        controller: _scroll,
        padding: const EdgeInsets.only(bottom: 64),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }

  /// Renders one block. [firstStop] is the index its first row occupies in the
  /// flat stop list, so a group can tell which of its rows holds the cursor.
  Widget _blockView(SettingsBlock block, int firstStop) {
    switch (block) {
      case SettingsHeading(:final text):
        return Text(
          text,
          style: const TextStyle(
            color: VixeoColors.textPrimary,
            fontSize: 26,
            fontWeight: FontWeight.w700,
          ),
        );

      case SettingsNote(:final text):
        return Padding(
          padding: const EdgeInsets.only(left: 4, right: 40, top: 2),
          child: Text(
            text,
            style: const TextStyle(
              color: VixeoColors.textMuted,
              fontSize: 20,
              height: 1.4,
            ),
          ),
        );

      case SettingsPrompt(:final text):
        return Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text(
            text,
            style: const TextStyle(
              color: VixeoColors.textPrimary,
              fontSize: 34,
              fontWeight: FontWeight.w700,
            ),
          ),
        );

      case SettingsGroup(:final rows):
        return SettingsCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) const SettingsDivider(),
                KeyedSubtree(
                  key: _stopKeys[firstStop + i],
                  child: SettingsRowView(
                    row: rows[i],
                    focused: _stop == firstStop + i,
                    onTap: () {
                      setState(() => _stop = firstStop + i);
                      _activate();
                    },
                  ),
                ),
              ],
            ],
          ),
        );

      case SettingsFacts():
        return SettingsFactsView(block: block);

      case SettingsIdentity():
        return SettingsIdentityView(block: block);

      case SettingsAttribution(:final lead, :final name, :final note):
        return Padding(
          padding: const EdgeInsets.only(left: 4, top: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    lead,
                    style: const TextStyle(
                      color: VixeoColors.textSecondary,
                      fontSize: 24,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(width: 10),
                  GradientText(
                    name,
                    // TMDB's own brand ramp, which its attribution guidance
                    // asks for when the wordmark itself isn't used.
                    gradient: const LinearGradient(
                      colors: [Color(0xFF90CEA1), Color(0xFF01B4E4)],
                    ),
                    style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.5,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                note,
                style: const TextStyle(
                  color: VixeoColors.textMuted,
                  fontSize: 18,
                  height: 1.4,
                ),
              ),
            ],
          ),
        );
    }
  }
}

/// Strips the overscroll indicator. A d-pad hits the end of a list constantly.
class _NoGlow extends ScrollBehavior {
  const _NoGlow();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;
}
