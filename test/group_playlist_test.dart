import 'package:fifteen/models/group_model.dart';
import 'package:fifteen/models/group_playlist.dart';
import 'package:fifteen/models/track_model.dart';
import 'package:fifteen/services/group_playlist_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final group = GroupModel(
    groupId: 'g',
    name: 'サークル同期',
    ownerId: 'a',
    memberIds: const ['a'],
    createdAt: DateTime(2026, 10, 1),
  );
  // 10/19〜10/25 の週。10/26（月）21:00 に届く。
  final playlist = GroupPlaylist(
    groupId: 'g',
    weekKey: '2026-10-19',
    endKey: '2026-10-25',
    deliveredAt: DateTime(2026, 10, 26, 21),
    memberCount: 6,
    dayCount: 7,
    tracks: const [],
  );
  GroupPlaylistEntry entry(DateTime? viewedAt) =>
      GroupPlaylistEntry(group: group, playlist: playlist, viewedAt: viewedAt);

  test('見ていなければ次の月曜 21:00 まで出す', () {
    expect(entry(null).showOnHome(DateTime(2026, 11, 2, 20, 59)), isTrue);
    expect(entry(null).showOnHome(DateTime(2026, 11, 2, 21)), isFalse);
  });

  test('見たら見た日の翌日 21:00 まで出す', () {
    final e = entry(DateTime(2026, 10, 28, 8));
    expect(e.showOnHome(DateTime(2026, 10, 29, 20, 59)), isTrue);
    expect(e.showOnHome(DateTime(2026, 10, 29, 21)), isFalse);
  });

  test('期間の表記', () {
    expect(playlist.rangeLabel, '10/19-10/25');
  });
  GroupPlaylistTrack t(String user, String day) => GroupPlaylistTrack(
        postId: '$user$day',
        userId: user,
        username: user,
        userIconUrl: null,
        cycleKey: day,
        createdAt: DateTime(2026, 10, 26),
        hasPhoto: false,
        track: TrackModel(
            trackId: 't', trackName: 'n', artistName: 'a', albumImageUrl: ''),
      );
  GroupPlaylist week(String start, String end, List<GroupPlaylistTrack> tracks,
          {int members = 2}) =>
      GroupPlaylist(
        groupId: 'g',
        weekKey: start,
        endKey: end,
        deliveredAt: DateTime(2026, 11, 2, 21),
        memberCount: members,
        dayCount: 7,
        tracks: tracks,
      );
  const days = [
    '2026-10-26',
    '2026-10-27',
    '2026-10-28',
    '2026-10-29',
    '2026-10-30',
    '2026-10-31',
    '2026-11-01',
  ];

  test('月をまたぐ週は両方の月に出す', () {
    expect(week('2026-10-26', '2026-11-01', const []).monthKeys,
        {'2026-10', '2026-11'});
    expect(week('2026-11-09', '2026-11-15', const []).monthKeys, {'2026-11'});
  });

  test('曲があった日の数', () {
    final p = week('2026-10-26', '2026-11-01',
        [t('a', days[0]), t('b', days[0]), t('a', days[3])]);
    expect(p.postedDayCount, 2);
  });

  test('全員が 7 日とも投稿した週だけ「全員揃った週」', () {
    final all = [
      for (final d in days) ...[t('a', d), t('b', d)]
    ];
    expect(week('2026-10-26', '2026-11-01', all).everyoneEveryDay, isTrue);
    expect(week('2026-10-26', '2026-11-01', all.sublist(1)).everyoneEveryDay,
        isFalse);
    expect(week('2026-10-26', '2026-11-01', all, members: 3).everyoneEveryDay,
        isFalse);
  });
}
