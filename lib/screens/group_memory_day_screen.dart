import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../constants/profile_fonts.dart';
import '../models/group_model.dart';
import '../models/post_model.dart';
import '../services/audio_player_service.dart';
import 'group_settings_sheet.dart' show GroupIconImage;

/// グループの Music Memory で、1 日ぶんのジャケットを並べる画面。
///
/// カレンダーの日をタップすると開く（グループの共有画面ではない）。
/// 自分が投稿していなくてもぼかさない。タップで 15 秒を流す。
///
/// デザインは仮（11/26）。Figma が来たら差し替える。
class GroupMemoryDayScreen extends StatefulWidget {
  final GroupModel group;

  /// その日にグループに載った投稿（古い順）。
  final List<PostModel> posts;

  const GroupMemoryDayScreen({
    super.key,
    required this.group,
    required this.posts,
  });

  static Future<void> push(
    BuildContext context, {
    required GroupModel group,
    required List<PostModel> posts,
  }) {
    if (posts.isEmpty) return Future.value();
    return Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => GroupMemoryDayScreen(group: group, posts: posts),
    ));
  }

  @override
  State<GroupMemoryDayScreen> createState() => _GroupMemoryDayScreenState();
}

class _GroupMemoryDayScreenState extends State<GroupMemoryDayScreen> {
  final AudioPlayerService _audio = AudioPlayerService();

  /// 流している投稿。
  String? _playingId;

  @override
  void dispose() {
    _audio.stopIfOwner(this);
    super.dispose();
  }

  Future<void> _toggle(PostModel p) async {
    if (_playingId == p.postId) {
      setState(() => _playingId = null);
      await _audio.stopIfOwner(this);
      return;
    }
    final url = p.track.previewUrl;
    if (url == null || url.isEmpty) return;
    setState(() => _playingId = p.postId);
    try {
      await _audio.playPreview(
        url,
        startFrom: Duration(milliseconds: p.audioStartMs),
        durationSeconds: p.audioDurationSec,
        owner: this,
      );
    } catch (_) {
      if (mounted && _playingId == p.postId) setState(() => _playingId = null);
    }
  }

  static const _weekdays = ['月', '火', '水', '木', '金', '土', '日'];

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final d = widget.posts.first.fifteenDay;
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      body: Stack(
        children: [
          GridView.builder(
            padding: EdgeInsets.fromLTRB(
                16, padding.top + 92, 16, padding.bottom + 32),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 20,
              crossAxisSpacing: 14,
              childAspectRatio: 0.72,
            ),
            itemCount: widget.posts.length,
            itemBuilder: (context, i) => _item(widget.posts[i]),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: padding.top,
            height: 80,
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
                Positioned(
                  left: 80,
                  right: 80,
                  top: 18,
                  child: Text(
                    '${d.month}月${d.day}日（${_weekdays[d.weekday - 1]}）',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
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
                  top: 43,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      GroupIconImage(
                          iconIndex: widget.group.iconIndex,
                          size: 14,
                          radius: 2),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          '${widget.group.name}　${widget.posts.length}曲',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF9B94A0),
                            fontSize: 13,
                            fontFamily: kSfProRounded,
                            height: 1.2,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _item(PostModel p) {
    final playing = _playingId == p.postId;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _toggle(p),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                    color: playing ? Colors.white : Colors.transparent,
                    width: 2),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    CachedNetworkImage(
                      imageUrl: p.track.albumImageUrl,
                      fit: BoxFit.cover,
                      errorWidget: (_, __, ___) =>
                          const ColoredBox(color: Color(0xFF3A383D)),
                    ),
                    if (playing)
                      const ColoredBox(
                        color: Color(0x66000000),
                        child: Icon(CupertinoIcons.pause_fill,
                            color: Colors.white, size: 36),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            p.track.trackName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
          ),
          Text(
            p.track.artistName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Color(0xFFA9A9A9), fontSize: 12),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              ClipOval(
                child: SizedBox(
                  width: 16,
                  height: 16,
                  child: (p.userIconUrl?.isNotEmpty ?? false)
                      ? CachedNetworkImage(
                          imageUrl: p.userIconUrl!,
                          fit: BoxFit.cover,
                          errorWidget: (_, __, ___) =>
                              const ColoredBox(color: Color(0xFF3A383D)),
                        )
                      : const ColoredBox(color: Color(0xFF3A383D)),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  p.username,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      const TextStyle(color: Color(0xFF9B94A0), fontSize: 11),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
