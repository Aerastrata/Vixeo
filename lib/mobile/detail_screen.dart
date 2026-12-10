import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../core/theme/app_theme.dart';
import '../features/auth/auth_controller.dart';
import '../features/detail/detail_controller.dart';
import 'home_screen.dart' show openItem;
import 'player_screen.dart';
import 'widgets.dart';

/// A title on a phone: backdrop header, logo, the facts line, Play, the
/// synopsis, then what the TV puts behind its tabs as plain sections down the
/// page: episodes (series), cast, the collection (movies) and More Like This.
///
/// Built on the TV page's providers ([itemDetailProvider], [seasonsProvider],
/// [episodesProvider], [featuredEpisodeProvider], [similarProvider],
/// [movieCollectionProvider]), so the two pages always agree on the data.
class MobileDetailScreen extends ConsumerStatefulWidget {
  const MobileDetailScreen({super.key, required this.item});

  /// What was tapped. Usually a row's lightweight DTO; the full item (people,
  /// streams, genres) is fetched on top of it. An episode opens its series.
  final BaseItemDto item;

  static Route<void> route(BaseItemDto item) =>
      MaterialPageRoute(builder: (_) => MobileDetailScreen(item: item));

  @override
  ConsumerState<MobileDetailScreen> createState() => _MobileDetailScreenState();
}

class _MobileDetailScreenState extends ConsumerState<MobileDetailScreen> {
  /// The season the episode list shows. Null until the user picks one, which
  /// means "the featured episode's season, else the first".
  String? _seasonId;

  /// The page is about the series when an episode was tapped.
  String get _pageId {
    final item = widget.item;
    if (item.type == BaseItemKind.episode && item.seriesId != null) {
      return item.seriesId!;
    }
    return item.id!;
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(itemDetailProvider(_pageId));
    return Scaffold(
      backgroundColor: VixeoColors.canvas,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: const _BackButton(),
      ),
      body: async.when(
        loading: () => const Center(
          child: CircularProgressIndicator(
            strokeWidth: 2.6,
            color: VixeoColors.textSecondary,
          ),
        ),
        error: (e, _) => MobileError(
          message: "Couldn't load this title.\n$e",
          onRetry: () => ref.invalidate(itemDetailProvider(_pageId)),
        ),
        data: _page,
      ),
    );
  }

  Widget _page(BaseItemDto item) {
    final isSeries = item.type == BaseItemKind.series;
    final featured = isSeries
        ? ref.watch(featuredEpisodeProvider(item.id!)).asData?.value
        : null;
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(child: _Header(item: item)),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: kMobileGutter),
          sliver: SliverList.list(
            children: [
              _Facts(item: item),
              const SizedBox(height: 16),
              _PlayButtons(item: item, featured: featured),
              const SizedBox(height: 18),
              if (featured != null) ...[
                Text(
                  itemTitle(featured),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
              ],
              _Overview(text: (featured ?? item).overview ?? item.overview),
              if (item.genres?.isNotEmpty == true) ...[
                const SizedBox(height: 10),
                Text(
                  item.genres!.join(' · '),
                  style: const TextStyle(
                    color: VixeoColors.textMuted,
                    fontSize: 13,
                  ),
                ),
              ],
              const SizedBox(height: 28),
            ],
          ),
        ),
        if (isSeries)
          SliverToBoxAdapter(
            child: _Episodes(
              seriesId: item.id!,
              seasonId: _seasonId ?? featured?.seasonId,
              onSeason: (id) => setState(() => _seasonId = id),
            ),
          ),
        SliverToBoxAdapter(child: _Cast(people: item.people ?? const [])),
        if (item.type == BaseItemKind.movie)
          SliverToBoxAdapter(child: _Collection(movieId: item.id!)),
        SliverToBoxAdapter(child: _Similar(itemId: item.id!)),
        SliverToBoxAdapter(
          child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 24),
        ),
      ],
    );
  }
}

class _BackButton extends StatelessWidget {
  const _BackButton();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(8),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          color: Color(0x66000000),
          shape: BoxShape.circle,
        ),
        child: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ header --

class _Header extends ConsumerWidget {
  const _Header({required this.item});

  final BaseItemDto item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.read(jellyfinServiceProvider);
    final width = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final height = width * 0.82;
    final logo = logoUrl(service, item, (260 * dpr).round());
    final name = Text(
      item.name ?? '',
      textAlign: TextAlign.center,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontSize: 28,
        fontWeight: FontWeight.w800,
        height: 1.05,
      ),
    );
    return SizedBox(
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          MobileArt(
            url: backdropUrl(service, item, (height * 16 / 9 * dpr).round()),
            alignment: Alignment.topCenter,
          ),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [
                  VixeoColors.canvas,
                  Color(0x99050505),
                  Color(0x00050505),
                  Color(0x80050505),
                ],
                stops: [0.0, 0.3, 0.65, 1.0],
              ),
            ),
          ),
          Positioned(
            left: kMobileGutter,
            right: kMobileGutter,
            bottom: 8,
            child: Center(
              child: logo == null
                  ? name
                  : ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: 260,
                        maxHeight: 90,
                      ),
                      child: CachedNetworkImage(
                        imageUrl: logo,
                        fit: BoxFit.contain,
                        fadeInDuration: const Duration(milliseconds: 200),
                        placeholder: (_, _) => const SizedBox.shrink(),
                        errorWidget: (_, _, _) => name,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Year · rating · runtime (or seasons) · community score.
class _Facts extends StatelessWidget {
  const _Facts({required this.item});

  final BaseItemDto item;

  @override
  Widget build(BuildContext context) {
    final parts = <String>[
      if (item.productionYear != null) '${item.productionYear}',
      if (item.officialRating?.isNotEmpty == true) item.officialRating!,
      if (item.type == BaseItemKind.series && item.childCount != null)
        '${item.childCount} season${item.childCount == 1 ? '' : 's'}'
      else
        ?runtimeLabel(item.runTimeTicks),
    ];
    final score = item.communityRating;
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10,
      runSpacing: 4,
      children: [
        for (final p in parts)
          Text(p, style: const TextStyle(color: VixeoColors.textSecondary)),
        if (score != null && score > 0)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.star_rounded,
                size: 16,
                color: VixeoColors.match,
              ),
              const SizedBox(width: 2),
              Text(
                score.toStringAsFixed(1),
                style: const TextStyle(color: VixeoColors.textSecondary),
              ),
            ],
          ),
      ],
    );
  }
}

/// Play (or Resume) and, when there is progress, Start over. For a series the
/// buttons act on the featured episode: Next Up, else the first episode.
class _PlayButtons extends StatelessWidget {
  const _PlayButtons({required this.item, required this.featured});

  final BaseItemDto item;
  final BaseItemDto? featured;

  @override
  Widget build(BuildContext context) {
    final target = featured ?? item;
    final progress = progressOf(target);
    final code = featured == null
        ? ''
        : ' ${[if (featured!.parentIndexNumber != null) 'S${featured!.parentIndexNumber}', if (featured!.indexNumber != null) 'E${featured!.indexNumber}'].join(' ')}';
    final play = PrimaryButton(
      label: '${progress != null ? 'Resume' : 'Play'}$code',
      icon: Icons.play_arrow_rounded,
      expand: true,
      onPressed: () =>
          Navigator.of(context).push(MobilePlayerScreen.route(target)),
    );
    if (progress == null) return play;
    return Column(
      children: [
        play,
        const SizedBox(height: 10),
        SecondaryButton(
          label: 'Start over',
          icon: Icons.replay_rounded,
          expand: true,
          onPressed: () => Navigator.of(
            context,
          ).push(MobilePlayerScreen.route(target, startFromBeginning: true)),
        ),
      ],
    );
  }
}

/// The synopsis, clamped to four lines until tapped.
class _Overview extends StatefulWidget {
  const _Overview({required this.text});

  final String? text;

  @override
  State<_Overview> createState() => _OverviewState();
}

class _OverviewState extends State<_Overview> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    if (text == null || text.isEmpty) return const SizedBox.shrink();
    return GestureDetector(
      onTap: () => setState(() => _open = !_open),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: Text(
          text,
          maxLines: _open ? null : 4,
          overflow: _open ? TextOverflow.visible : TextOverflow.ellipsis,
          style: const TextStyle(
            color: VixeoColors.textSecondary,
            fontSize: 14.5,
            height: 1.45,
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- episodes --

class _Episodes extends ConsumerWidget {
  const _Episodes({
    required this.seriesId,
    required this.seasonId,
    required this.onSeason,
  });

  final String seriesId;
  final String? seasonId;
  final ValueChanged<String> onSeason;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seasons = ref.watch(seasonsProvider(seriesId)).asData?.value;
    if (seasons == null || seasons.isEmpty) return const SizedBox.shrink();
    final current = seasons.firstWhere(
      (s) => s.id == seasonId,
      orElse: () => seasons.first,
    );
    final episodes = ref
        .watch(episodesProvider((seriesId: seriesId, seasonId: current.id!)))
        .asData
        ?.value;
    return Padding(
      padding: const EdgeInsets.only(bottom: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle('Episodes'),
          if (seasons.length > 1)
            SizedBox(
              height: 38,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: kMobileGutter),
                itemCount: seasons.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, i) {
                  final s = seasons[i];
                  final on = s.id == current.id;
                  return ChoiceChip(
                    label: Text(s.name ?? 'Season ${s.indexNumber ?? i + 1}'),
                    selected: on,
                    showCheckmark: false,
                    onSelected: (_) => onSeason(s.id!),
                    backgroundColor: VixeoColors.surface,
                    selectedColor: VixeoColors.focusFill,
                    side: BorderSide.none,
                    labelStyle: TextStyle(
                      color: on ? VixeoColors.onFocus : VixeoColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(kMobileRadius),
                    ),
                  );
                },
              ),
            ),
          const SizedBox(height: 12),
          if (episodes == null)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2.6)),
            )
          else
            for (final e in episodes) _EpisodeTile(episode: e),
        ],
      ),
    );
  }
}

class _EpisodeTile extends ConsumerWidget {
  const _EpisodeTile({required this.episode});

  final BaseItemDto episode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.read(jellyfinServiceProvider);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    const w = 136.0;
    final progress = progressOf(episode);
    final watched = episode.userData?.played == true;
    return InkWell(
      onTap: () =>
          Navigator.of(context).push(MobilePlayerScreen.route(episode)),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: kMobileGutter,
          vertical: 8,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: w,
                height: w * 9 / 16,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    MobileArt(url: landscapeUrl(service, episode, w, dpr)),
                    const Center(
                      child: Icon(
                        Icons.play_circle_outline_rounded,
                        size: 34,
                        color: Color(0xDDFFFFFF),
                      ),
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
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${episode.indexNumber ?? ''}. ${episode.name ?? ''}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      if (runtimeLabel(episode.runTimeTicks) case final r?)
                        Text(
                          r,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: VixeoColors.textMuted,
                          ),
                        ),
                      if (watched) ...[
                        const SizedBox(width: 8),
                        const Icon(
                          Icons.check_circle_rounded,
                          size: 15,
                          color: VixeoColors.accent,
                        ),
                      ],
                    ],
                  ),
                  if (episode.overview?.isNotEmpty == true) ...[
                    const SizedBox(height: 4),
                    Text(
                      episode.overview!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: VixeoColors.textSecondary,
                        height: 1.35,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------ cast & rows --

class _Cast extends ConsumerWidget {
  const _Cast({required this.people});

  final List<BaseItemPerson> people;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cast = people
        .where((p) => p.type == PersonKind.actor)
        .take(30)
        .toList();
    if (cast.isEmpty) return const SizedBox.shrink();
    final service = ref.read(jellyfinServiceProvider);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    const size = 84.0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle('Cast'),
          SizedBox(
            height: size + 50,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: kMobileGutter),
              itemCount: cast.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, i) {
                final p = cast[i];
                final url = (p.id != null && p.primaryImageTag != null)
                    ? service.imageUrl(
                        p.id!,
                        tag: p.primaryImageTag,
                        maxWidth: (size * dpr).round(),
                      )
                    : null;
                return SizedBox(
                  width: size,
                  child: Column(
                    children: [
                      ClipOval(
                        child: SizedBox(
                          width: size,
                          height: size,
                          child: url == null
                              ? const ColoredBox(
                                  color: VixeoColors.surfaceHigh,
                                  child: Icon(
                                    Icons.person_rounded,
                                    color: Colors.white24,
                                    size: 40,
                                  ),
                                )
                              : MobileArt(
                                  url: url,
                                  alignment: Alignment.topCenter,
                                ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        p.name ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (p.role?.isNotEmpty == true)
                        Text(
                          p.role!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: VixeoColors.textMuted,
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _Collection extends ConsumerWidget {
  const _Collection({required this.movieId});

  final String movieId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(movieCollectionProvider(movieId)).asData?.value;
    if (data == null) return const SizedBox.shrink();
    return _PosterRow(title: data.title, items: data.items);
  }
}

class _Similar extends ConsumerWidget {
  const _Similar({required this.itemId});

  final String itemId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(similarProvider(itemId)).asData?.value;
    if (items == null || items.isEmpty) return const SizedBox.shrink();
    return _PosterRow(title: 'More Like This', items: items);
  }
}

class _PosterRow extends ConsumerWidget {
  const _PosterRow({required this.title, required this.items});

  final String title;
  final List<BaseItemDto> items;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.read(jellyfinServiceProvider);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    const w = 108.0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionTitle(title),
          SizedBox(
            height: w * 1.5,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: kMobileGutter),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, i) => GestureDetector(
                onTap: () => openItem(context, items[i]),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(kMobileRadius),
                  child: SizedBox(
                    width: w,
                    child: MobileArt(url: posterUrl(service, items[i], w, dpr)),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
