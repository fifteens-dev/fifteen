import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../models/group_playlist.dart';
import '../services/audio_player_service.dart';
import '../services/group_playlist_service.dart';
import '../services/post_photo_service.dart';
import '../services/post_service.dart';
import '../services/reaction_picker_service.dart';
import '../widgets/common/app_toast.dart';
import '../widgets/reaction_overlay.dart' show kReactionEmojis;
import 'group_settings_sheet.dart' show GroupIconImage;

/// 週のプレイリストをストーリーの形で見せる画面。
///
/// 1 曲ずつ 15 秒のプレビューを流し、終わったら次の曲へ。最後の曲の次は
/// 次のグループのプレイリストへ進む。右側のタップで次、左側で前、
/// 長押しで一時停止、下へのスワイプか × で閉じる。
///
/// 開いたプレイリストには見た印を付ける（[GroupPlaylistService.markViewed]）。
///
/// 見た目は Figma 6515:11942 / 6541:11988（写真あり）と 6718:12553（写真なし）。
/// 上の 7 本は曜日で、今の曜日の線はその日に投稿した人の何人目かまで白くなる。
class GroupPlaylistScreen extends StatefulWidget {
  final List<GroupPlaylistEntry> entries;
  final int initialIndex;
  final String uid;

  /// プレイリストを開いたとき（ホームの輪をすぐグレーにする）。
  final void Function(GroupPlaylistEntry entry)? onOpened;

  const GroupPlaylistScreen({
    super.key,
    required this.entries,
    required this.initialIndex,
    required this.uid,
    this.onOpened,
  });

  static Future<void> open(
    BuildContext context, {
    required List<GroupPlaylistEntry> entries,
    required int initialIndex,
    required String uid,
    void Function(GroupPlaylistEntry entry)? onOpened,
  }) {
    if (entries.isEmpty) return Future.value();
    return Navigator.of(context).push(PageRouteBuilder(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (_, __, ___) => GroupPlaylistScreen(
        entries: entries,
        initialIndex: initialIndex,
        uid: uid,
        onOpened: onOpened,
      ),
      transitionsBuilder: (_, anim, __, child) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(
          scale: Tween(begin: 0.96, end: 1.0).animate(anim),
          child: child,
        ),
      ),
    ));
  }

  @override
  State<GroupPlaylistScreen> createState() => _GroupPlaylistScreenState();
}

class _GroupPlaylistScreenState extends State<GroupPlaylistScreen>
    with SingleTickerProviderStateMixin {
  /// 1 曲を見せる長さ（プレビューと同じ 15 秒）。
  static const Duration _perTrack = Duration(seconds: 15);

  final AudioPlayerService _audio = AudioPlayerService();
  late final AnimationController _progress =
      AnimationController(vsync: this, duration: _perTrack)
        ..addStatusListener((s) {
          if (s == AnimationStatus.completed) _next();
        });

  late int _entryIndex =
      widget.initialIndex.clamp(0, widget.entries.length - 1);
  int _trackIndex = 0;

  /// 投稿の写真（postId → URL）。無い・見られないものは null。
  final Map<String, String?> _photos = {};

  GroupPlaylistEntry get _entry => widget.entries[_entryIndex];
  List<GroupPlaylistTrack> get _tracks => _entry.playlist.tracks;
  GroupPlaylistTrack? get _track => _tracks.isEmpty
      ? null
      : _tracks[_trackIndex.clamp(0, _tracks.length - 1)];

  @override
  void initState() {
    super.initState();
    _enterEntry();
  }

  @override
  void dispose() {
    _progress.dispose();
    _audio.stop();
    super.dispose();
  }

  void _enterEntry() {
    final e = _entry;
    GroupPlaylistService.instance
        .markViewed(e.group.groupId, e.playlist.weekKey, widget.uid);
    widget.onOpened?.call(e);
    _startTrack();
  }

  void _startTrack() {
    final t = _track;
    if (t == null) return;
    _progress.forward(from: 0);
    final url = t.track.previewUrl;
    if (url != null && url.isNotEmpty) {
      _audio.playPreview(url, durationSeconds: _perTrack.inSeconds);
    } else {
      _audio.stop();
    }
    _loadPhoto(t);
    // 次の曲の写真も先に引いておく。
    if (_trackIndex + 1 < _tracks.length) _loadPhoto(_tracks[_trackIndex + 1]);
  }

  void _loadPhoto(GroupPlaylistTrack t) {
    if (!t.hasPhoto || _photos.containsKey(t.postId)) return;
    _photos[t.postId] = null;
    PostPhotoService.instance.photoUrl(t.postId).then((url) {
      if (!mounted || url == null) return;
      setState(() => _photos[t.postId] = url);
    });
  }

  void _next() {
    if (_trackIndex + 1 < _tracks.length) {
      setState(() => _trackIndex++);
      _startTrack();
    } else if (_entryIndex + 1 < widget.entries.length) {
      setState(() {
        _entryIndex++;
        _trackIndex = 0;
      });
      _enterEntry();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  void _previous() {
    if (_trackIndex > 0) {
      setState(() => _trackIndex--);
    } else if (_entryIndex > 0) {
      setState(() {
        _entryIndex--;
        _trackIndex = _tracks.length - 1;
      });
    }
    _startTrack();
  }

  void _pause() {
    _progress.stop();
    _audio.pause();
  }

  void _resume() {
    _progress.forward();
    _audio.resume();
  }

  /// 投稿へのリアクション。ピッカーを出している間は止めておく。
  Future<void> _pickReaction(BuildContext buttonCtx, GroupPlaylistTrack t) async {
    final box = buttonCtx.findRenderObject() as RenderBox?;
    if (box == null) return;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    HapticFeedback.selectionClick();
    _pause();
    final emoji = await ReactionPickerService.show(
        emojis: kReactionEmojis, anchorRect: rect);
    if (!mounted) return;
    _resume();
    if (emoji == null) return;
    HapticFeedback.lightImpact();
    try {
      await PostService()
          .setReaction(postId: t.postId, emoji: emoji, userId: widget.uid);
    } catch (_) {
      if (mounted) AppToast.show(context, 'リアクションに失敗しました');
    }
  }

  /// 曲がその週の何曜日の投稿か（月=0〜日=6）。
  static int _weekdayOf(GroupPlaylistTrack t) {
    final d = _dateOf(t.cycleKey);
    return d == null ? 0 : d.weekday - 1;
  }

  static DateTime? _dateOf(String key) {
    final p = key.split('-').map(int.tryParse).toList();
    if (p.length != 3 || p.contains(null)) return null;
    return DateTime(p[0]!, p[1]!, p[2]!);
  }

  static const _weekdays = ['月', '火', '水', '木', '金', '土', '日'];

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // Figma は 402 幅。カードの中は Figma の座標をそのまま縮尺して置く。
    final s = media.size.width / 402;
    final cardTop = media.padding.top;
    final cardHeight =
        math.min(714 * s, media.size.height - cardTop - media.padding.bottom);
    final track = _track;
    return Scaffold(
      backgroundColor: _bg,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) =>
            d.localPosition.dx < media.size.width / 3 ? _previous() : _next(),
        onLongPressStart: (_) => _pause(),
        onLongPressEnd: (_) => _resume(),
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) > 300) Navigator.of(context).maybePop();
        },
        child: Stack(
          children: [
            Positioned(
              left: 0,
              right: 0,
              top: cardTop,
              height: cardHeight,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(9 * s),
                child: track == null
                    ? const ColoredBox(color: _bg)
                    : _card(track, s, cardHeight),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Figma 6515:11942（写真あり）/ 6718:12553（写真なし）。
  Widget _card(GroupPlaylistTrack t, double s, double height) {
    final photo = _photos[t.postId];
    final e = _entry;
    final day = _weekdayOf(t);
    final sameDay = [
      for (final x in _tracks)
        if (x.cycleKey == t.cycleKey) x,
    ];
    final nth = sameDay.indexOf(t);
    final date = _dateOf(t.cycleKey);
    // 下の段（ユーザー・曲）はカードの下端から置く（背の低い iPhone でも切れない）。
    double fromBottom(double figmaTop) => height - (714 - figmaTop) * s;

    return Stack(
      children: [
        if (photo != null)
          Positioned.fill(
            child: CachedNetworkImage(
              imageUrl: photo,
              fit: BoxFit.cover,
              errorWidget: (_, __, ___) => const ColoredBox(color: _bg),
            ),
          )
        else ...[
          const Positioned.fill(child: ColoredBox(color: _bg)),
          Positioned(
            left: 4 * s,
            top: 265 * s,
            child: SvgPicture.asset('assets/playlist/waveform.svg',
                width: 392 * s, height: 36 * s),
          ),
          Positioned(
            left: 80 * s,
            top: 156 * s,
            width: 242 * s,
            height: 242 * s,
            child: _jacket(t, 7 * s),
          ),
        ],

        // 曜日ごとの進み具合
        Positioned(
          left: 8 * s,
          top: 9 * s,
          width: 385 * s,
          height: 19 * s,
          child: AnimatedBuilder(
            animation: _progress,
            builder: (context, _) => CustomPaint(
              painter: _DayBarsPainter(
                scale: s,
                current: day,
                fraction: sameDay.isEmpty
                    ? 0
                    : (nth + _progress.value) / sameDay.length,
              ),
            ),
          ),
        ),
        for (var i = 0; i < 7; i++)
          Positioned(
            left: (8 + i * 56) * s,
            width: 49 * s,
            top: (9 + 7) * s,
            child: Text(
              _weekdays[i],
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 10 * s,
                letterSpacing: -0.1 * s,
                color: i == day ? Colors.white : _sub,
                fontWeight: i == day ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),

        // グループ名・週・その日の何人目か
        Positioned(
          left: 11 * s,
          top: 35 * s,
          child: GroupIconImage(
              iconIndex: e.group.iconIndex, size: 32 * s, radius: 7 * s),
        ),
        Positioned(
          left: 55 * s,
          right: 50 * s,
          top: 37 * s,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                e.group.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12 * s,
                  height: 1.2,
                  letterSpacing: -0.12 * s,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
              Text(
                '${e.playlist.rangeLabel}　'
                '${_weekdays[day]}曜日${nth + 1}/${sameDay.length}人目',
                maxLines: 1,
                style: TextStyle(fontSize: 12 * s, height: 1.2, color: _sub),
              ),
            ],
          ),
        ),
        Positioned(
          left: 356 * s,
          top: 29 * s,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.of(context).maybePop(),
            child: Padding(
              padding: EdgeInsets.all(12 * s),
              child: SvgPicture.asset('assets/playlist/close.svg',
                  width: 20 * s, height: 20 * s),
            ),
          ),
        ),

        // 投稿した人
        Positioned(
          left: 22 * s,
          top: fromBottom(574),
          width: 32 * s,
          height: 32 * s,
          child: ClipOval(
            child: (t.userIconUrl?.isNotEmpty ?? false)
                ? CachedNetworkImage(
                    imageUrl: t.userIconUrl!,
                    fit: BoxFit.cover,
                    errorWidget: (_, __, ___) =>
                        const ColoredBox(color: _placeholder),
                  )
                : const ColoredBox(color: _placeholder),
          ),
        ),
        Positioned(
          left: 63 * s,
          right: 70 * s,
          top: fromBottom(577),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                t.username,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12 * s,
                  letterSpacing: -0.12 * s,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                  shadows: _shadow,
                ),
              ),
              if (date != null)
                Text(
                  '${date.month}/${date.day}（${_weekdays[day]}）の1曲',
                  style: TextStyle(
                    fontSize: 8 * s,
                    color: const Color(0xFFA9A9A9),
                    shadows: _shadow,
                  ),
                ),
            ],
          ),
        ),
        if (t.userId != widget.uid)
          Positioned(
            left: 348 * s,
            top: fromBottom(574),
            child: Builder(
              builder: (buttonCtx) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _pickReaction(buttonCtx, t),
                child: SvgPicture.asset('assets/playlist/smile.svg',
                    width: 32 * s, height: 32 * s),
              ),
            ),
          ),

        // 曲（ジャケット・曲名・アーティスト・再生の進み）
        Positioned(
          left: 14 * s,
          top: fromBottom(621),
          width: 374 * s,
          height: 72 * s,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16 * s),
            child: ColoredBox(
              color: const Color(0x80000000),
              child: Stack(
                children: [
                  Positioned(
                    left: 8 * s,
                    top: 8 * s,
                    width: 56 * s,
                    height: 56 * s,
                    child: _jacket(t, 7 * s),
                  ),
                  Positioned(
                    left: 72 * s,
                    right: 14 * s,
                    top: 0,
                    bottom: 0,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t.track.trackName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13 * s,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                        Text(
                          t.track.artistName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11 * s,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    left: 15 * s,
                    top: 70 * s,
                    width: 345 * s,
                    height: 2 * s,
                    child: AnimatedBuilder(
                      animation: _progress,
                      builder: (context, _) => CustomPaint(
                        painter: _LinePainter(
                          scale: s,
                          fraction: _progress.value,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _jacket(GroupPlaylistTrack t, double radius) => ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: CachedNetworkImage(
          imageUrl: t.track.albumImageUrl,
          fit: BoxFit.cover,
          errorWidget: (_, __, ___) => const ColoredBox(color: _placeholder),
        ),
      );

  static const _bg = Color(0xFF121212);
  static const _sub = Color(0xFFCAC9C6);
  static const _placeholder = Color(0xFF3A383D);

  /// 写真の上でも名前が読めるように薄く影を付ける。
  static const _shadow = [Shadow(blurRadius: 6, color: Color(0x66000000))];
}

/// 上の 7 本（月〜日）。過ぎた曜日は白、今の曜日はその日の何人目かまで白。
/// Figma Frame 972 / Line 252: 49 幅を 56 おき、太さ 2 の丸い端。
class _DayBarsPainter extends CustomPainter {
  final double scale;
  final int current;
  final double fraction;

  _DayBarsPainter({
    required this.scale,
    required this.current,
    required this.fraction,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..strokeWidth = 2 * scale
      ..strokeCap = StrokeCap.round;
    const y = 0.0;
    for (var i = 0; i < 7; i++) {
      final x0 = i * 56 * scale;
      final x1 = x0 + 49 * scale;
      paint.color = i < current ? Colors.white : const Color(0xFFCAC9C6);
      canvas.drawLine(Offset(x0, y), Offset(x1, y), paint);
      if (i == current && fraction > 0) {
        paint.color = Colors.white;
        canvas.drawLine(Offset(x0, y),
            Offset(x0 + (x1 - x0) * fraction.clamp(0.0, 1.0), y), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DayBarsPainter old) =>
      old.current != current || old.fraction != fraction || old.scale != scale;
}

/// 曲の再生の進み（Figma Line 255 / 256）。
class _LinePainter extends CustomPainter {
  final double scale;
  final double fraction;

  _LinePainter({required this.scale, required this.fraction});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..strokeWidth = 2 * scale
      ..strokeCap = StrokeCap.round;
    final y = size.height / 2;
    final x0 = scale;
    final x1 = size.width - scale;
    paint.color = const Color(0xFFCAC9C6);
    canvas.drawLine(Offset(x0, y), Offset(x1, y), paint);
    if (fraction > 0) {
      paint.color = Colors.white;
      canvas.drawLine(
          Offset(x0, y), Offset(x0 + (x1 - x0) * fraction, y), paint);
    }
  }

  @override
  bool shouldRepaint(_LinePainter old) =>
      old.fraction != fraction || old.scale != scale;
}
