import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../constants/profile_fonts.dart';
import '../models/group_model.dart';
import '../models/group_playlist.dart';
import '../models/post_model.dart';
import '../services/music_memory_cycle_service.dart';
import '../services/group_playlist_service.dart';
import '../services/group_service.dart';
import '../widgets/variable_blur.dart';
import 'group_memory_day_screen.dart';
import 'group_playlist_screen.dart';
import 'group_settings_sheet.dart' show GroupIconImage;
import 'music_memory_month_screen.dart';

/// グループの Music Memory。カレンダーとプレイリストの 2 画面。
///
/// Figma 6788:12922（カレンダー）/ 6846:12974・6846:13092（プレイリスト）。
/// 横スライドか、上のタブのタップで切り替える。
///
/// - カレンダー: 1 日に最大 4 枚のジャケット。タップでその日のジャケット一覧
///   （[GroupMemoryDayScreen]）。自分が投稿していなくてもぼかさない。
/// - プレイリスト: 月ごとの週のプレイリスト。月をまたぐ週は両方の月に出す。
class GroupMusicMemoryScreen extends StatefulWidget {
  final GroupModel group;
  final String uid;

  const GroupMusicMemoryScreen({
    super.key,
    required this.group,
    required this.uid,
  });

  static Future<void> push(
    BuildContext context, {
    required GroupModel group,
    required String uid,
  }) {
    return Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => GroupMusicMemoryScreen(group: group, uid: uid),
    ));
  }

  @override
  State<GroupMusicMemoryScreen> createState() => _GroupMusicMemoryScreenState();
}

class _GroupMusicMemoryScreenState extends State<GroupMusicMemoryScreen> {
  final PageController _pages = PageController();

  /// グループに載った投稿（古い順）。読み込み中は null。
  List<PostModel>? _posts;

  /// 週のプレイリスト（新しい週から）。読み込み中は null。
  List<GroupPlaylist>? _playlists;

  @override
  void initState() {
    super.initState();
    GroupService().loadGroupPosts(widget.group).then((posts) {
      if (mounted) setState(() => _posts = posts);
    });
    GroupPlaylistService.instance.listAll(widget.group.groupId).then((list) {
      if (mounted) setState(() => _playlists = list);
    });
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _goTo(int page) => _pages.animateToPage(page,
      duration: const Duration(milliseconds: 280), curve: Curves.easeOutCubic);

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    final fadeH = MediaQuery.sizeOf(context).height * 0.3;
    return Scaffold(
      backgroundColor: _bg,
      body: Stack(
        children: [
          Positioned.fill(
            child: PageView(
              controller: _pages,
              children: [
                _CalendarPage(
                  group: widget.group,
                  posts: _posts,
                  topInset: topInset,
                ),
                _PlaylistPage(
                  group: widget.group,
                  uid: widget.uid,
                  playlists: _playlists,
                  topInset: topInset,
                ),
              ],
            ),
          ),
          // 上の帯のぼかし（自分の Music Memory と同じ）。
          const Positioned.fill(
            child: IgnorePointer(
              child: VariableBlur(fullUntil: 0.0, fadeEnd: 0.2, passes: 2),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: fadeH,
            child: const IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xA6121212), Color(0x00121212)],
                  ),
                ),
              ),
            ),
          ),
          _Header(
            group: widget.group,
            topInset: topInset,
            pages: _pages,
            onTab: _goTo,
          ),
        ],
      ),
    );
  }

  static const _bg = Color(0xFF121212);
}

// ── ヘッダー ────────────────────────────────────────────

/// 戻る・「Music Memory」・グループ名・タブ（カレンダー / プレイリスト）。
/// 戻るボタンはどちらの画面でも出す。
class _Header extends StatelessWidget {
  final GroupModel group;
  final double topInset;
  final PageController pages;
  final ValueChanged<int> onTab;

  const _Header({
    required this.group,
    required this.topInset,
    required this.pages,
    required this.onTab,
  });

  static const _grey = Color(0xFF9B94A0);

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      top: topInset,
      height: 92,
      child: Stack(
        children: [
          Positioned(
            left: 20,
            top: 8,
            width: 44,
            height: 44,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.of(context).maybePop(),
              child: Container(
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: Color(0xFF1E1E1E),
                ),
                alignment: Alignment.center,
                child: const Icon(CupertinoIcons.chevron_left,
                    color: Colors.white, size: 20),
              ),
            ),
          ),
          const Positioned(
            left: 0,
            right: 0,
            top: 18,
            child: Text(
              'Music Memory',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white,
                fontSize: 19,
                fontWeight: FontWeight.w600,
                fontFamily: kSfProRounded,
                height: 1.2,
              ),
            ),
          ),
          Positioned(
            left: 80,
            right: 80,
            top: 41,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                GroupIconImage(iconIndex: group.iconIndex, size: 14, radius: 2),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    group.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: _grey,
                      fontSize: 13,
                      fontFamily: kSfProRounded,
                      height: 1.2,
                    ),
                  ),
                ),
              ],
            ),
          ),
          // タブ。Figma は 183 幅の中に「カレンダー」(0) と「プレイリスト」(105)、
          // 下線 53 幅は 5 / 117 の位置。スライドに合わせて下線と色を動かす。
          Positioned(
            top: 62,
            left: 0,
            right: 0,
            child: Center(
              child: SizedBox(
                width: 183,
                height: 22,
                child: AnimatedBuilder(
                  animation: pages,
                  builder: (context, _) {
                    final t =
                        pages.hasClients && pages.position.hasContentDimensions
                            ? (pages.page ?? 0).clamp(0.0, 1.0)
                            : 0.0;
                    return Stack(
                      children: [
                        _tab('カレンダー', 0, 1 - t, () => onTab(0)),
                        _tab('プレイリスト', 105, t, () => onTab(1)),
                        Positioned(
                          left: 5 + 112 * t,
                          top: 19,
                          width: 53,
                          height: 2,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(1),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// [active] は 0（選ばれていない）〜 1（選ばれている）。
  Widget _tab(String label, double left, double active, VoidCallback onTap) {
    return Positioned(
      left: left,
      top: 0,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Text(
          label,
          style: TextStyle(
            color: Color.lerp(_grey, Colors.white, active),
            fontSize: 13,
            fontWeight: FontWeight.w600,
            fontFamily: kSfProRounded,
            height: 1.2,
          ),
        ),
      ),
    );
  }
}

// ── カレンダー ──────────────────────────────────────────

class _CalendarPage extends StatefulWidget {
  final GroupModel group;
  final List<PostModel>? posts;
  final double topInset;

  const _CalendarPage({
    required this.group,
    required this.posts,
    required this.topInset,
  });

  @override
  State<_CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends State<_CalendarPage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  /// グループができた月から今月まで（新しい→古い）。
  List<String> _monthsNewToOld() {
    final now = DateTime.now();
    final c = widget.group.createdAt;
    final out = <String>[];
    var y = now.year;
    var m = now.month;
    while (y > c.year || (y == c.year && m >= c.month)) {
      out.add('$y-${m.toString().padLeft(2, '0')}');
      if (--m < 1) {
        m = 12;
        y--;
      }
    }
    return out.isEmpty
        ? ['${now.year}-${now.month.toString().padLeft(2, '0')}']
        : out;
  }

  /// 今日（無ければ昨日）から遡って、誰かが投稿した日が続いた日数。
  int _streak(List<PostModel> posts) {
    final days = {for (final p in posts) p.fifteenDay};
    var cursor = MusicMemoryCycleService.fifteenDayOf(DateTime.now());
    if (!days.contains(cursor)) {
      cursor = cursor.subtract(const Duration(days: 1));
    }
    var n = 0;
    while (days.contains(cursor)) {
      n++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    return n;
  }

  void _openDay(List<PostModel> posts) {
    GroupMemoryDayScreen.push(context, group: widget.group, posts: posts);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final posts = widget.posts;
    if (posts == null) {
      return const Center(
          child: CupertinoActivityIndicator(color: Colors.white));
    }
    final byMonth = <String, List<PostModel>>{};
    for (final p in posts) {
      final d = p.fifteenDay;
      final key = '${d.year}-${d.month.toString().padLeft(2, '0')}';
      (byMonth[key] ??= []).add(p);
    }
    final months = _monthsNewToOld();
    // reverse:true で「いちばん下 = 今月＋記録カード」から見せる（自分のものと同じ）。
    return ListView(
      reverse: true,
      physics: const BouncingScrollPhysics(),
      children: [
        SizedBox(height: 40 + MediaQuery.paddingOf(context).bottom),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 83),
          child: MusicMemoryRecordCard(
            musicCount: posts.length,
            streak: _streak(posts),
          ),
        ),
        const SizedBox(height: 55),
        for (final m in months) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: MusicMemoryMonthBlock(
              monthKey: m,
              posts: byMonth[m] ?? const [],
              onDayTap: _openDay,
              fullHouseCount: widget.group.memberIds.length,
            ),
          ),
          const SizedBox(height: 55),
        ],
        SizedBox(height: widget.topInset + 64),
      ],
    );
  }
}

// ── プレイリスト ────────────────────────────────────────

class _PlaylistPage extends StatefulWidget {
  final GroupModel group;
  final String uid;
  final List<GroupPlaylist>? playlists;
  final double topInset;

  const _PlaylistPage({
    required this.group,
    required this.uid,
    required this.playlists,
    required this.topInset,
  });

  @override
  State<_PlaylistPage> createState() => _PlaylistPageState();
}

class _PlaylistPageState extends State<_PlaylistPage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  /// 選んでいる月（'YYYY-MM'）。まだ決めていなければ null（今月か最後の月）。
  String? _month;

  final ScrollController _chips = ScrollController();

  /// カードの地の色。新しい週から順に繰り返す（Figma の 6 色）。
  static const _cardColors = [
    Color(0xFF3B2341),
    Color(0xFF203A3C),
    Color(0xFF3D2A22),
    Color(0xFF1E2A48),
    Color(0xFF2E3520),
    Color(0xFF43202B),
  ];

  @override
  void dispose() {
    _chips.dispose();
    super.dispose();
  }

  /// プレイリストがかかる月（古い→新しい）。間の月も埋める。
  List<String> _months(List<GroupPlaylist> list) {
    final keys = {for (final p in list) ...p.monthKeys}.toList()..sort();
    if (keys.isEmpty) return const [];
    final out = <String>[];
    var y = int.parse(keys.first.substring(0, 4));
    var m = int.parse(keys.first.substring(5, 7));
    final last = keys.last;
    while (true) {
      final k = '$y-${m.toString().padLeft(2, '0')}';
      out.add(k);
      if (k == last) break;
      if (++m > 12) {
        m = 1;
        y++;
      }
    }
    return out;
  }

  void _open(GroupPlaylist p) {
    GroupPlaylistScreen.open(
      context,
      entries: [
        GroupPlaylistEntry(group: widget.group, playlist: p, viewedAt: null),
      ],
      initialIndex: 0,
      uid: widget.uid,
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final list = widget.playlists;
    if (list == null) {
      return const Center(
          child: CupertinoActivityIndicator(color: Colors.white));
    }
    final top = widget.topInset + 109;
    if (list.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: top, left: 32, right: 32),
        child: const Align(
          alignment: Alignment.topCenter,
          child: Text(
            '最初のプレイリストは月曜21時に届きます',
            textAlign: TextAlign.center,
            style: TextStyle(color: Color(0xFF8F8894), fontSize: 14),
          ),
        ),
      );
    }

    final months = _months(list);
    final now = DateTime.now();
    final thisMonth = '${now.year}-${now.month.toString().padLeft(2, '0')}';
    final selected =
        _month ?? (months.contains(thisMonth) ? thisMonth : months.last);
    final weeks = [
      for (final p in list)
        if (p.monthKeys.contains(selected)) p,
    ];
    final newest = list.first;

    return ListView(
      padding: EdgeInsets.only(
          top: top, bottom: 40 + MediaQuery.paddingOf(context).bottom),
      physics: const BouncingScrollPhysics(),
      children: [
        SizedBox(
          height: 65,
          child: ListView.separated(
            controller: _chips,
            scrollDirection: Axis.horizontal,
            // 新しい月が右。最初は右端（今の月）を見せる。
            reverse: true,
            padding: const EdgeInsets.symmetric(horizontal: 17),
            itemCount: months.length,
            separatorBuilder: (_, __) => const SizedBox(width: 13),
            itemBuilder: (context, i) {
              final m = months[months.length - 1 - i];
              return _MonthChip(
                monthKey: m,
                selected: m == selected,
                onTap: () => setState(() => _month = m),
              );
            },
          ),
        ),
        const SizedBox(height: 17),
        for (final p in weeks) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _WeekCard(
              playlist: p,
              color: _cardColors[list.indexOf(p) % _cardColors.length],
              isNewest: identical(p, newest),
              uid: widget.uid,
              onTap: () => _open(p),
            ),
          ),
          const SizedBox(height: 13),
        ],
      ],
    );
  }
}

/// 月の丸（65 角）。選んでいる月は白地に黒字。
class _MonthChip extends StatelessWidget {
  final String monthKey;
  final bool selected;
  final VoidCallback onTap;

  const _MonthChip({
    required this.monthKey,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final month = int.parse(monthKey.substring(5, 7));
    final year = monthKey.substring(2, 4);
    final color = selected ? Colors.black : const Color(0xFF8F8894);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: 65,
        height: 65,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: selected ? Colors.white : null,
          border: selected
              ? null
              : Border.all(color: const Color(0xFF2A282D), width: 2),
        ),
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('$month月',
                style: TextStyle(
                    color: color,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    height: 1.2)),
            Text('‘$year',
                style: TextStyle(color: color, fontSize: 11, height: 1.48)),
          ],
        ),
      ),
    );
  }
}

/// 週のカード（370×121）。左に期間と「N人 × D日　M曲」、右に 3 枚のカード。
///
/// 一番新しい週でまだ見ていなければ「NEW」。全員が 7 日とも投稿した週は
/// 「全員揃った週」と虹色の枠。
class _WeekCard extends StatelessWidget {
  final GroupPlaylist playlist;
  final Color color;
  final bool isNewest;
  final String uid;
  final VoidCallback onTap;

  const _WeekCard({
    required this.playlist,
    required this.color,
    required this.isNewest,
    required this.uid,
    required this.onTap,
  });

  static const _rainbow = LinearGradient(colors: [
    Color(0xFFECB8FF),
    Color(0xFF8CB2F1),
    Color(0xFF8DCABB),
    Color(0xFFABDB85),
    Color(0xFFEFC56C),
  ]);

  String get _range {
    String md(String key) {
      final p = key.split('-');
      return p.length == 3 ? '${int.parse(p[1])}/${int.parse(p[2])}' : key;
    }

    return '${md(playlist.weekKey)} - ${md(playlist.endKey)}';
  }

  @override
  Widget build(BuildContext context) {
    final full = playlist.everyoneEveryDay;
    final covers = playlist.tracks.take(3).toList();
    final body = Stack(
      children: [
        Positioned(
          left: 23,
          top: 51,
          right: 160,
          child: FittedBox(
            alignment: Alignment.centerLeft,
            fit: BoxFit.scaleDown,
            child: Text(
              _range,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 24,
                fontWeight: FontWeight.w700,
                fontFamily: kSfProRounded,
                height: 1.2,
              ),
            ),
          ),
        ),
        Positioned(
          left: 23,
          top: 91,
          child: Text(
            '${playlist.memberCount}人 × ${playlist.postedDayCount}日　'
            '${playlist.trackCount}曲',
            style: const TextStyle(
                color: Color(0xFFCDC7CF), fontSize: 12, height: 1.2),
          ),
        ),
        // 3 枚のカード。Figma の外接枠の中心に、傾けて置く。
        for (final (i, spec) in const [
          (232.3, 60.2, -8.19),
          (275.1, 52.6, -1.36),
          (310.1, 60.2, 7.97),
        ].indexed)
          if (i < covers.length)
            Positioned(
              left: spec.$1 - 26,
              top: spec.$2 - 46,
              child: Transform.rotate(
                angle: spec.$3 * 3.141592653589793 / 180,
                child: _MiniCard(track: covers[i]),
              ),
            ),
        Positioned(
          left: 21,
          top: 16,
          child: isNewest
              ? StreamBuilder<DateTime?>(
                  stream: GroupPlaylistService.instance
                      .watchViewedAt(playlist.groupId, playlist.weekKey, uid),
                  builder: (context, snap) =>
                      snap.connectionState != ConnectionState.waiting &&
                              snap.data == null
                          ? _badge('NEW', null)
                          : full
                              ? _badge('全員揃った週', _rainbow)
                              : const SizedBox.shrink(),
                )
              : full
                  ? _badge('全員揃った週', _rainbow)
                  : const SizedBox.shrink(),
        ),
      ],
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        height: 121,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(23),
          color: full ? null : color,
          gradient: full ? _rainbow : null,
        ),
        padding: full ? const EdgeInsets.all(2.5) : EdgeInsets.zero,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(full ? 20.5 : 23),
          child: ColoredBox(
            color: color,
            // 枠のぶん中身がずれないよう、枠の内側でも Figma の位置に置く。
            child: full
                ? Transform.translate(
                    offset: const Offset(-2.5, -2.5), child: body)
                : body,
          ),
        ),
      ),
    );
  }

  /// 「NEW」（#F0B8FF）/「全員揃った週」（虹色）。高さ 22、角丸 26。
  Widget _badge(String label, Gradient? gradient) {
    return Container(
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        color: gradient == null ? const Color(0xFFF0B8FF) : null,
        gradient: gradient,
      ),
      child: Text(
        label,
        style: TextStyle(
          color: gradient == null ? const Color(0xFF18151B) : Colors.black,
          fontSize: 10,
          fontWeight: FontWeight.w900,
          height: 1.2,
        ),
      ),
    );
  }
}

/// 週のカードの右に重ねる小さな投稿カード（52×92）。
///
/// Figma は投稿カードの画像。ここではジャケットと曲名・名前で縮めて描く
/// （2 倍の大きさで組んで縮める）。
class _MiniCard extends StatelessWidget {
  final GroupPlaylistTrack track;

  const _MiniCard({required this.track});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 52,
      height: 92,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: const Color(0x1AFFFFFF)),
        boxShadow: const [
          BoxShadow(
              color: Color(0x47000000), blurRadius: 6, offset: Offset(0, 2)),
          BoxShadow(
              color: Color(0x6B000000),
              blurRadius: 24,
              spreadRadius: -2,
              offset: Offset(0, 8)),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(5),
        child: FittedBox(
          fit: BoxFit.fill,
          child: SizedBox(
            width: 104,
            height: 184,
            child: ColoredBox(
              color: const Color(0xFF1C212A),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 104,
                    height: 104,
                    child: CachedNetworkImage(
                      imageUrl: track.track.albumImageUrl,
                      fit: BoxFit.cover,
                      errorWidget: (_, __, ___) =>
                          const ColoredBox(color: Color(0xFF3A383D)),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(7, 8, 7, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(track.username,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 7)),
                        const SizedBox(height: 8),
                        Text(track.track.trackName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w700)),
                        Text(track.track.artistName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Color(0xFFA9A9A9), fontSize: 7)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
