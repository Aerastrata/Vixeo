import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../core/theme/app_theme.dart';
import '../features/auth/auth_controller.dart';
import '../features/home/home_controller.dart';
import 'detail_screen.dart';
import 'player_screen.dart';
import 'widgets.dart';

/// Home on a phone: the same data as the TV's Home (spotlight + rows, from
/// [homeDataProvider]) as a vertical scroll: a swipeable spotlight on top and
/// horizontally scrolling rows beneath. Pull down to refresh.
class MobileHomeScreen extends ConsumerWidget {
  const MobileHomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(homeDataProvider(HomeFilter.all));
    return async.when(
      loading: () => const Center(
        child: CircularProgressIndicator(
          strokeWidth: 2.6,
          color: VixeoColors.textSecondary,
        ),
      ),
      error: (e, _) => MobileError(
        message: "Couldn't load your library.\n$e",
        onRetry: () => ref.invalidate(homeDataProvider(HomeFilter.all)),
      ),
      data: (data) => RefreshIndicator(
        color: VixeoColors.textPrimary,
        backgroundColor: VixeoColors.surface,
        onRefresh: () => ref.refresh(homeDataProvider(HomeFilter.all).future),
        child: CustomScrollView(
          slivers: [
            if (data.spotlight.isNotEmpty)
              SliverToBoxAdapter(child: _Spotlight(items: data.spotlight)),
            const SliverToBoxAdapter(child: SizedBox(height: 20)),
            for (final row in data.rows)
              SliverToBoxAdapter(child: _Row(row: row)),
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        ),
      ),
    );
  }
}

void openItem(BuildContext context, BaseItemDto item) {
  Navigator.of(context).push(MobileDetailScreen.route(item));
}

// --------------------------------------------------------------- spotlight --

class _Spotlight extends ConsumerStatefulWidget {
  const _Spotlight({required this.items});

  final List<BaseItemDto> items;

  @override
  ConsumerState<_Spotlight> createState() => _SpotlightState();
}

class _SpotlightState extends ConsumerState<_Spotlight> {
  final PageController _pages = PageController();
  int _page = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  /// Advances every 8s, restarting whenever the user swipes so it never moves
  /// a page out from under a thumb.
  void _schedule() {
    _timer?.cancel();
    if (widget.items.length < 2) return;
    _timer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (!_pages.hasClients) return;
      final next = (_page + 1) % widget.items.length;
      _pages.animateToPage(
        next,
        duration: const Duration(milliseconds: 500),
        curve: Curves.easeInOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final service = ref.read(jellyfinServiceProvider);
    // Taller than 16:9 so the art fills the top of a portrait screen; the
    // backdrop is cropped to its top-centre, where faces usually are.
    final height = width * 1.05;
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          NotificationListener<ScrollStartNotification>(
            onNotification: (n) {
              if (n.dragDetails != null) _schedule();
              return false;
            },
            child: PageView.builder(
              controller: _pages,
              itemCount: widget.items.length,
              onPageChanged: (i) => setState(() => _page = i),
              itemBuilder: (context, i) {
                final item = widget.items[i];
                return GestureDetector(
                  onTap: () => openItem(context, item),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      MobileArt(
                        url: backdropUrl(
                          service,
                          item,
                          (height * 16 / 9 * dpr).round(),
                        ),
                        alignment: Alignment.topCenter,
                      ),
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: [
                              VixeoColors.canvas,
                              Color(0xB3050505),
                              Color(0x00050505),
                              Color(0x66050505),
                            ],
                            stops: [0.0, 0.28, 0.6, 1.0],
                          ),
                        ),
                      ),
                      Positioned(
                        left: kMobileGutter,
                        right: kMobileGutter,
                        bottom: 92,
                        child: _TitleArt(item: item, maxHeight: 84),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          Positioned(
            left: kMobileGutter,
            right: kMobileGutter,
            bottom: 24,
            child: Row(
              children: [
                Expanded(
                  child: PrimaryButton(
                    label: 'Play',
                    icon: Icons.play_arrow_rounded,
                    onPressed: () => Navigator.of(
                      context,
                    ).push(MobilePlayerScreen.route(widget.items[_page])),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: SecondaryButton(
                    label: 'More info',
                    icon: Icons.info_outline_rounded,
                    onPressed: () => openItem(context, widget.items[_page]),
                  ),
                ),
              ],
            ),
          ),
          if (widget.items.length > 1)
            Positioned(
              left: 0,
              right: 0,
              bottom: 8,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < widget.items.length; i++)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 250),
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      width: i == _page ? 16 : 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: i == _page
                            ? VixeoColors.textPrimary
                            : VixeoColors.textMuted,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// A title's logo art, falling back to its name in type.
class _TitleArt extends ConsumerWidget {
  const _TitleArt({required this.item, required this.maxHeight});

  final BaseItemDto item;
  final double maxHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.read(jellyfinServiceProvider);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final url = logoUrl(service, item, (280 * dpr).round());
    final text = Text(
      item.name ?? '',
      textAlign: TextAlign.center,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontSize: 30,
        fontWeight: FontWeight.w800,
        height: 1.05,
      ),
    );
    if (url == null) return Center(child: text);
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight, maxWidth: 280),
        child: CachedNetworkImage(
          imageUrl: url,
          fit: BoxFit.contain,
          fadeInDuration: const Duration(milliseconds: 200),
          placeholder: (_, _) => const SizedBox.shrink(),
          errorWidget: (_, _, _) => text,
        ),
      ),
    );
  }
}

// -------------------------------------------------------------------- rows --

class _Row extends ConsumerWidget {
  const _Row({required this.row});

  final MediaRow row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.read(jellyfinServiceProvider);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final landscape = row.landscape;
    final cardW = landscape ? 232.0 : 116.0;
    final artH = landscape ? cardW * 9 / 16 : cardW * 3 / 2;
    // Landscape cards carry a caption, posters don't (the art names itself).
    final rowH = landscape ? artH + 44 : artH;
    return Padding(
      padding: const EdgeInsets.only(bottom: 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionTitle(row.title),
          SizedBox(
            height: rowH,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: kMobileGutter),
              itemCount: row.items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, i) {
                final item = row.items[i];
                final progress = progressOf(item);
                void onTap() => row.resumeRow
                    ? Navigator.of(context).push(MobilePlayerScreen.route(item))
                    : openItem(context, item);
                final art = ClipRRect(
                  borderRadius: BorderRadius.circular(kMobileRadius),
                  child: SizedBox(
                    width: cardW,
                    height: artH,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        MobileArt(
                          url: landscape
                              ? landscapeUrl(service, item, cardW, dpr)
                              : posterUrl(service, item, cardW, dpr),
                        ),
                        if (progress != null)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: ProgressBar(value: progress),
                          ),
                      ],
                    ),
                  ),
                );
                return GestureDetector(
                  onTap: onTap,
                  onLongPress: row.resumeRow
                      ? () => openItem(context, item)
                      : null,
                  child: landscape
                      ? SizedBox(
                          width: cardW,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              art,
                              const SizedBox(height: 8),
                              Text(
                                item.type == BaseItemKind.episode
                                    ? (item.seriesName ?? '')
                                    : (item.name ?? ''),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (item.type == BaseItemKind.episode)
                                Text(
                                  itemTitle(item),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: VixeoColors.textSecondary,
                                  ),
                                ),
                            ],
                          ),
                        )
                      : art,
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
