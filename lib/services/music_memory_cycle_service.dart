import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';

/// Music Memory 投稿サイクルの状態を保持するシングルトン。
///
/// サーバ（Cloud Functions `musicMemoryDailyNotification`）が毎日 19:00〜23:30 JST の
/// ランダムな時刻に通知を発火し、その実発火時刻を Firestore
/// `music_memory_state/current.notifiedAt` に記録する。これが「投稿サイクルの境界」。
///
/// - タイムライン表示: `createdAt >= currentCycleStart`（＝直近 notifiedAt 以降）のみ。
/// 投稿ルール（2026-11-02〜）。時刻はすべて JST:
/// - 投稿: 21:00 〜 翌日 20:59（＝次の通知まで）。
/// - 写真の追加: 28:00（翌 4:00）まで。28:00 を過ぎてから投稿した人は足せない。
///   （11/17 に一度なくしたが、11/25 に戻した）
/// - 通知: 25:00（翌 1:00）を過ぎたら送らない。
class MusicMemoryCycleService {
  MusicMemoryCycleService._();
  static final MusicMemoryCycleService _instance =
      MusicMemoryCycleService._();
  factory MusicMemoryCycleService() => _instance;

  static const String _docPath = 'music_memory_state/current';

  /// 「15s Day」境界の履歴コレクション。ドキュメントID = JST の日付キー。
  static const String _cyclesCollection = 'music_memory_cycles';

  DateTime? _notifiedAt;
  String? _cycleKey;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _sub;

  /// アプリ起動時に一度呼ぶ。状態ドキュメントの購読を開始する。
  void start() {
    _sub ??= FirebaseFirestore.instance
        .doc(_docPath)
        .snapshots()
        .listen((snap) {
      final data = snap.data();
      final ts = data?['notifiedAt'];
      _notifiedAt = ts is Timestamp ? ts.toDate() : null;
      final key = data?['lastNotifiedDate'];
      _cycleKey = key is String ? key : null;
    }, onError: (_) {});
  }

  void dispose() {
    _sub?.cancel();
    _sub = null;
  }

  /// 直近に発火した通知時刻（サイクル開始）。未取得/未発火なら null。
  DateTime? get notifiedAt => _notifiedAt;

  /// 今のサイクルの鍵（JST の日付。例 '2026-10-11'）。
  ///
  /// 「1 サイクル 1 投稿」の引換券（post_claims）の ID に使う。
  /// セキュリティルールも同じ値を見るので、名前と中身を勝手に変えないこと。
  String? get cycleKey => _cycleKey;

  /// 購読が届く前でも確実に通知時刻が欲しいとき用の 1 回取得。
  /// 取得できた値はキャッシュにも反映する（Live Activity の起動判定などで使う）。
  Future<DateTime?> fetchNotifiedAt() async {
    try {
      final snap = await FirebaseFirestore.instance.doc(_docPath).get();
      final data = snap.data();
      final key = data?['lastNotifiedDate'];
      if (key is String) _cycleKey = key;
      final ts = data?['notifiedAt'];
      if (ts is Timestamp) {
        _notifiedAt = ts.toDate();
        return _notifiedAt;
      }
    } catch (_) {}
    return _notifiedAt;
  }

  /// [cycleStart] の回の投稿締切（翌日 20:59:59 JST）。
  static DateTime postDeadlineFor(DateTime cycleStart) =>
      _jstDayStart(cycleStart)
          .add(const Duration(hours: 45))
          .subtract(const Duration(seconds: 1));

  /// [cycleStart] の回の写真追加の締切（28:00 = 翌 4:00 JST）。
  static DateTime photoDeadlineFor(DateTime cycleStart) =>
      _jstDayStart(cycleStart).add(const Duration(hours: 28));

  /// [cycleStart] の回で通知を止める時刻（25:00 = 翌 1:00 JST）。
  /// Live Activity もここで閉じる。
  static DateTime quietFromFor(DateTime cycleStart) =>
      _jstDayStart(cycleStart).add(const Duration(hours: 25));

  /// 直近 [limit] 件の「15s Day」を新しい→古い順で返す。
  ///
  /// 1 件目（最新）は現在進行中のサイクルで、[MusicMemoryDayWindow.end] は
  /// 「次の通知が来るまで」＝現時点では未確定なので `null` になる。
  /// 履歴が無い期間（通知が発火していない日）は要素として現れない。
  List<MusicMemoryDayWindow>? _daysCache;
  DateTime? _daysCachedAt;

  /// 境界の一覧は 1 日 1 回しか増えない。プロフィールを開くたびに引き直すと
  /// 無駄なので、しばらく使い回す。
  static const Duration _daysCacheTtl = Duration(minutes: 10);

  Future<List<MusicMemoryDayWindow>> loadDays({int limit = 40}) async {
    final cached = _daysCache;
    final at = _daysCachedAt;
    if (cached != null &&
        at != null &&
        DateTime.now().difference(at) < _daysCacheTtl) {
      return cached;
    }
    try {
      final snap = await FirebaseFirestore.instance
          .collection(_cyclesCollection)
          .orderBy('notifiedAt', descending: true)
          .limit(limit)
          .get();

      final starts = <({String key, DateTime start})>[];
      for (final d in snap.docs) {
        final ts = d.data()['notifiedAt'];
        if (ts is! Timestamp) continue;
        starts.add((key: d.id, start: ts.toDate()));
      }
      if (starts.isEmpty) return const [];

      // 新しい→古い順。各サイクルの終端は「1つ新しいサイクルの開始」。
      final days = [
        for (var i = 0; i < starts.length; i++)
          MusicMemoryDayWindow(
            key: starts[i].key,
            start: starts[i].start,
            end: i == 0 ? null : starts[i - 1].start,
          ),
      ];
      _daysCache = days;
      _daysCachedAt = DateTime.now();
      return days;
    } catch (_) {
      return const [];
    }
  }

  /// 連続して投稿している日数。
  ///
  /// [days] は新しい順の境界、[postedAt] は投稿の時刻。
  ///
  /// 今日のサイクルにまだ投稿が無いときは、そこから数え始めない。
  /// 21:00 を過ぎてすぐは誰も投稿していないので、そこで途切れた扱いに
  /// すると、毎晩いったん 0 に見えてしまう。
  static int streakOf({
    required List<MusicMemoryDayWindow> days,
    required Iterable<DateTime> postedAt,
  }) {
    if (days.isEmpty) return 0;

    final posted = <String>{};
    for (final at in postedAt) {
      final key = dayKeyAt(days, at);
      if (key != null) posted.add(key);
    }
    if (posted.isEmpty) return 0;

    var i = posted.contains(days.first.key) ? 0 : 1;
    var streak = 0;
    for (; i < days.length; i++) {
      if (!posted.contains(days[i].key)) break;
      streak++;
    }
    return streak;
  }

  /// [streakOf] の、境界の取得込み版。
  Future<int> streakDays(Iterable<DateTime> postedAt) async {
    if (postedAt.isEmpty) return 0;
    return streakOf(days: await loadDays(limit: 40), postedAt: postedAt);
  }

  /// [at] が属する「15s Day」のキー（＝直近の通知が発火した JST 暦日）。
  /// 対応するサイクルが [days] に無ければ null。
  static String? dayKeyAt(List<MusicMemoryDayWindow> days, DateTime at) {
    for (final d in days) {
      if (d.contains(at)) return d.key;
    }
    return null;
  }

  /// ホームタイムライン表示の下限（現サイクル開始＝直近 notifiedAt）。
  /// 投稿は24時間を超えても、次の通知が来るまで表示し続ける（次の通知で前サイクル分が外れる）。
  /// 状態未取得・未発火のときは now-24h をフォールバックにして空表示を防ぐ。
  DateTime get currentCycleStart =>
      _notifiedAt ?? DateTime.now().subtract(const Duration(hours: 24));

  /// 今の回の投稿締切（翌日 20:59:59）。notifiedAt が無いときは null。
  DateTime? get currentPostDeadline {
    final start = _notifiedAt;
    return start == null ? null : postDeadlineFor(start);
  }

  /// 今の回の写真追加の締切（28:00）。notifiedAt が無いときは null。
  DateTime? get currentPhotoDeadline {
    final start = _notifiedAt;
    return start == null ? null : photoDeadlineFor(start);
  }

  /// 今が投稿できる時間帯か（通知 21:00 以降）。
  ///
  /// 締切（翌日 20:59）のすぐ後に次の通知が来るので、通知が来ていれば
  /// いつでも投稿できる。
  bool get canPostNow {
    final start = _notifiedAt;
    if (start == null) return false;
    return !DateTime.now().isBefore(start);
  }

  /// 持っている [notifiedAt] が古くなっていれば取り直す。
  ///
  /// 通知は毎日 21:00。アプリを開いたままその時刻をまたぐと、持っている
  /// notifiedAt が前日のものになる。そのままだと新しいサイクルに入った
  /// のに前日の締切で判定してしまい、投稿できなくなる。
  ///
  /// 次の通知予定（翌日 21:00）を過ぎていたら取り直す。
  Future<DateTime?> ensureFreshNotifiedAt() async {
    final cached = _notifiedAt;
    if (cached == null) return fetchNotifiedAt();
    final nextFire = _jstDayStart(cached).add(const Duration(hours: 45));
    if (DateTime.now().isBefore(nextFire)) return cached;
    return fetchNotifiedAt();
  }

  /// [canPostNow] と同じ判定。ただし通知時刻が未取得なら取りに行く。
  ///
  /// 投稿ボタンのように「アプリを開いた直後に押される」経路では
  /// [notifiedAt] がまだ null のことがあり、そのまま見ると
  /// 「通知前」と誤判定してしまう。
  Future<bool> ensureCanPostNow() async {
    if (_notifiedAt == null) await fetchNotifiedAt();
    return canPostNow;
  }

  /// [createdAt] が今の回の投稿締切（翌日 20:59）を過ぎているか。
  /// 次の通知が遅れたときくらいしか true にならない。
  bool isLate(DateTime createdAt) {
    final deadline = currentPostDeadline;
    if (deadline == null) return false;
    return createdAt.toUtc().isAfter(deadline);
  }

  /// [t] が属する 15s Day の日付（0:00）。21:00 からがその日で、
  /// 翌日 20:59 までは前日（投稿は [PostModel.fifteenDay]）。
  static DateTime fifteenDayOf(DateTime t) {
    final d = t.subtract(const Duration(hours: 21));
    return DateTime(d.year, d.month, d.day);
  }

  /// [cycleStart] の JST 暦日の 0:00 の instant。締切はすべてここから数える。
  static DateTime _jstDayStart(DateTime cycleStart) {
    // instant を JST の壁時計（フィールドが JST 値の UTC DateTime）に変換。
    final jst = cycleStart.toUtc().add(const Duration(hours: 9));
    // JST 暦日の 0:00（壁時計）を UTC フィールドとして構築し、9h 引いて instant 化。
    return DateTime.utc(jst.year, jst.month, jst.day)
        .subtract(const Duration(hours: 9));
  }
}

/// 「15s Day」1 日分の時間窓。
///
/// 暦日（0:00 区切り）ではなく **通知が来てから次の通知が来るまで**を 1 日と数える。
/// 例: 9/2 の 15s Day = 9/2 の通知(19:00) 〜 9/3 の通知。
class MusicMemoryDayWindow {
  /// JST の日付キー（"2026-09-02"）。通知が発火した暦日。
  final String key;

  /// 開始（＝その日の通知発火時刻）。
  final DateTime start;

  /// 終了（＝次の通知発火時刻）。進行中のサイクルでは null。
  final DateTime? end;

  const MusicMemoryDayWindow({
    required this.key,
    required this.start,
    this.end,
  });

  bool get isCurrent => end == null;

  /// 表示用の短いラベル（"9/2"）。
  String get label {
    final parts = key.split('-');
    if (parts.length != 3) return key;
    return '${int.parse(parts[1])}/${int.parse(parts[2])}';
  }

  bool contains(DateTime at) =>
      !at.isBefore(start) && (end == null || at.isBefore(end!));
}
