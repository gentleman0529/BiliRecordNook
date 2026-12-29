import 'dart:async';
import 'dart:convert';

import 'package:bili_music_next/bili_client.dart';
import 'package:bili_music_next/listening_state.dart';
import 'package:bili_music_next/music_library.dart';
import 'package:bili_music_next/music_panels.dart';
import 'package:bili_music_next/music_player.dart';
import 'package:bili_music_next/music_screens.dart';
import 'package:bili_music_next/track.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Store implements SharedPreferencesAsync {
  final data = <String, String>{};
  final failures = <String>{};
  @override
  Future<String?> getString(String key) async => data[key];
  @override
  Future<void> setString(String key, String value) async {
    if (failures.contains(key)) throw StateError('模拟存储空间不足');
    data[key] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio implements AudioPlayer {
  final starts = <Duration>[];
  Completer<void>? gate;
  bool offline = false;
  @override
  bool playing = false;
  @override
  Duration position = Duration.zero;
  @override
  Duration get bufferedPosition => position;
  @override
  Duration get duration => const Duration(minutes: 4);
  @override
  ProcessingState get processingState => ProcessingState.ready;
  @override
  Stream<PlaybackEvent> get playbackEventStream => const Stream.empty();
  @override
  Stream<PlayerState> get playerStateStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    await gate?.future;
    if (offline) throw StateError('离线');
    position = initialPosition ?? Duration.zero;
    starts.add(position);
    return duration;
  }

  @override
  Future<void> play() async {
    playing = true;
  }

  @override
  Future<void> pause() async {
    playing = false;
  }

  @override
  Future<void> stop() async {
    playing = false;
    position = Duration.zero;
  }

  @override
  Future<void> seek(Duration? value, {int? index}) async {
    position = value!;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _a = Track(
  video: 'content://demo/1',
  part: '1',
  title: '同一投稿 P1',
  seconds: 240,
);
const _b = Track(
  video: 'content://demo/1',
  part: '2',
  title: '同一投稿 P2',
  seconds: 240,
);
const _c = Track(video: 'content://demo/3', title: '漫游曲目', seconds: 240);
const _songs = [_a, _b, _c];
const _offset = Duration(milliseconds: 74520);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Store store;
  late MusicLibrary library;
  late MusicPlayer player;
  late _Audio audio;
  Future<void> reopen() async {
    library = MusicLibrary(store);
    await library.initialize();
    audio = _Audio();
    player = MusicPlayer(api: BiliClient(), library: library, audio: audio);
    player.restoreQueue();
  }

  setUp(() async {
    store = _Store();
    await reopen();
    await library.update(favorites: _songs);
  });

  test('划掉后台后按分 P 恢复，暂停展示且不增加历史，点播放才载入原进度', () async {
    await player.playList(_songs, source: 'favorites', start: 1);
    audio.position = _offset;
    await player.onTaskRemoved();
    await reopen();
    expect(player.now?.key, _b.key);
    expect(player.position, _offset);
    expect(player.playbackState.value.updatePosition, _offset);
    expect(player.mediaItem.value?.id, _b.key);
    expect(player.playing, isFalse);
    expect(audio.starts, isEmpty);
    expect(library.data.playCounts[_b.key], 1);
    await player.play();
    expect(audio.starts, [_offset]);
    expect(player.playing, isTrue);
    await player.skipToNext();
    expect(player.now?.key, _c.key);
    expect(audio.starts.last, Duration.zero);
  });

  test('冷启动上一首第一次归零，第二次切到前一首', () async {
    await player.playList(_songs, start: 1, source: 'favorites');
    await player.seek(_offset);
    await reopen();
    await player.skipToPrevious();
    expect(player.position, Duration.zero);
    expect(audio.starts, isEmpty);
    await reopen();
    await player.skipToPrevious();
    expect(player.now?.key, _a.key);
  });

  test('漫游不会覆盖收藏断点，排序后按新队列继续，离线重试保持秒数', () async {
    await player.playList(_songs, start: 1, source: 'favorites');
    await player.seek(_offset);
    await player.startRoaming(_c);
    await player.seek(const Duration(seconds: 12));
    await reopen();
    expect(player.roaming, isTrue);
    expect(player.now?.key, _c.key);
    expect(player.position.inSeconds, 12);
    const reordered = [_c, _b, _a];
    audio.offline = true;
    await player.resumeList(reordered, 'favorites');
    expect(player.error, isNotNull);
    expect(player.position, _offset);
    expect(player.roaming, isFalse);
    await player.onTaskRemoved();
    await reopen();
    expect(player.now?.key, _b.key);
    await player.play();
    expect(audio.starts.single, _offset);
    await player.skipToNext();
    expect(player.now?.key, _a.key);
  });

  test('加载时暂停，迟到的音源不能自动出声', () async {
    final gate = audio.gate = Completer<void>();
    final opening = player.playList(_songs, source: 'favorites', start: 1);
    await Future<void>.delayed(Duration.zero);
    await player.pause();
    gate.complete();
    await opening;
    expect(player.playing, isFalse);
    await player.play();
    expect(player.playing, isTrue);
  });

  test('只有旧历史和队列时取最近一首，已删除歌曲不误定位', () async {
    await library.import(const LibraryData(history: [_b, _a], queue: [_a, _b]));
    await reopen();
    expect(player.now?.key, _b.key);
    await library.import(const LibraryData(history: [_b, _a], queue: [_a]));
    await reopen();
    expect(player.now, isNull);
    expect(player.mediaItem.value, isNull);
  });

  test('合并可重复，保留本机队列、登录和进度，完整覆盖后旧进度无效', () async {
    store.data['bili_session'] = 'local-only';
    await player.playList(_songs, source: 'favorites', start: 1);
    await player.seek(_offset);
    const other = LibraryData(
      favorites: [
        _b,
        Track(video: 'new', title: '新收藏'),
      ],
      history: [_a],
      queue: [_a],
      playlists: [
        NamedPlaylist('1', '测试', [_a, _b]),
      ],
    );
    await library.import(other, merge: true);
    await library.import(other, merge: true);
    expect(player.playing, isTrue);
    expect(library.data.favorites.length, 4);
    expect(library.data.playlists.single.tracks.length, 2);
    expect(library.data.encode(), isNot(contains('local-only')));
    await reopen();
    expect(player.position, _offset);
    await player.stop();
    await library.import(other);
    player.restoreQueue();
    expect(player.now?.key, _a.key);
    expect(player.position, Duration.zero);
    await reopen();
    expect(player.position, Duration.zero);
    expect(store.data['bili_session'], 'local-only');
  });

  test('损坏备份不能被当作空歌单，旧版部分列表只能合并', () async {
    final fields = jsonDecode(library.data.encode()) as Map<String, dynamic>;
    for (final bad in [
      {...fields}..remove('queue'),
      {...fields, 'favorites': '[]'},
      {
        ...fields,
        'history': [false],
      },
      {
        ...fields,
        'playlists': [
          {'id': 'a', 'name': '歌单'},
        ],
      },
      {
        ...fields,
        'favorites': [
          {'video': '', 'title': '空编号'},
        ],
      },
      {'favorites': '{broken'},
      {
        'user_playlists_enhanced': [
          {'id': '1', 'name': '缺列表'},
        ],
      },
      {
        'user_playlists_enhanced': [
          {'id': '1', 'name': '不完整', 'songCount': 2},
        ],
        'playlist_songs_1': [],
      },
    ]) {
      expect(() => LibraryData.decode(jsonEncode(bad)), throwsFormatException);
    }
    final partial = LibraryData.decode('{"favorites":"[]"}');
    await expectLater(library.import(partial), throwsFormatException);
    expect(library.data.favorites, _songs);
  });

  test('写入失败不改变内存或已保存的曲库，随后仍可操作', () async {
    store.failures.add('music_library_v1');
    await expectLater(library.import(const LibraryData()), throwsStateError);
    expect(library.data.favorites, _songs);
    store.failures.clear();
    await reopen();
    expect(library.data.favorites.map((t) => t.key), _songs.map((t) => t.key));
    await library.toggleFavorite(_b);
    expect(library.isFavorite(_b), isFalse);
  });

  test('移除队列最后一首后清空底栏和通知，歌单自己的断点仍在', () async {
    await player.playList([_a], source: 'favorites');
    await player.seek(_offset);
    await player.removeFromQueue(0);
    await library.flush();
    expect(player.now, isNull);
    expect(player.mediaItem.value, isNull);
    expect(player.playing, isFalse);
    await reopen();
    expect(player.items, isEmpty);
    expect(player.now, isNull);
    expect(library.data.listening.lists['favorites']?.position, _offset);
  });

  test('合并期间切歌，保留新队列和导入的历史', () async {
    final importing = library.import(
      const LibraryData(history: [_c]),
      merge: true,
    );
    final play = player.playList(_songs, start: 1, source: 'favorites');
    await Future.wait([importing, play]);
    await library.flush();
    await reopen();
    expect(library.data.history.map((t) => t.key), [_b.key, _c.key]);
    expect(player.now?.key, _b.key);
  });

  test('旧版队列完整匹配唯一歌单才显示定位，不猜测重名来源', () async {
    await library.import(
      const LibraryData(favorites: _songs, queue: _songs, history: [_b]),
    );
    await reopen();
    await library.flush();
    expect(library.data.listening.lists['favorites']?.findIn(_songs), 1);
    await library.import(
      const LibraryData(
        favorites: _songs,
        queue: _songs,
        history: [_b],
        playlists: [NamedPlaylist('abc', '另外一份', _songs)],
      ),
    );
    await reopen();
    expect(library.data.listening.lists, isEmpty);
  });

  for (final size in [const Size(360, 760), const Size(640, 360)]) {
    testWidgets('长歌单从顶部定位到第 38 首且不会开始播放 $size', (tester) async {
      await reopen();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      final tracks = List.generate(
        80,
        (i) => Track(
          video: 'content://sample/$i',
          title: '曲目 ${i + 1}',
          seconds: 240,
        ),
      );
      final mark = ListenPoint(tracks[37].video, '', _offset);
      await library.update(
        queue: tracks,
        playlists: [NamedPlaylist('abc', '通勤', tracks)],
        listening: ListeningState(
          current: mark,
          source: 'list:abc',
          lists: {'list:abc': mark},
        ),
      );
      player.restoreQueue();
      final model = AppModel(player, library, player.api);
      await tester.pumpWidget(
        MaterialApp(
          home: LibraryTracks(model: model, list: LibraryList.named, id: 'abc'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('上次听到 · 第 38 首 · 1:14'), findsOneWidget);
      expect(find.byType(MiniPlayer), findsOneWidget);
      await tester.tap(find.byTooltip('定位到第 38 首'));
      await tester.pumpAndSettle();
      final row = find.byWidgetPredicate((w) => w is SongRow && w.highlighted);
      expect(row, findsOneWidget);
      expect(tester.getCenter(row).dy, closeTo(size.height / 2, 30));
      expect(audio.starts, isEmpty);
      await tester.tap(find.byTooltip('播放'));
      await tester.pumpAndSettle();
      expect(audio.starts, [_offset]);
    });
  }

  testWidgets('覆盖后立即清空旧媒体和底栏', (tester) async {
    await tester.runAsync(() async {
      await reopen();
      await player.playList(_songs, source: 'favorites');
      await player.stop();
      await library.import(const LibraryData());
      player.restoreQueue();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MiniPlayer(model: AppModel(player, library, player.api)),
        ),
      ),
    );
    expect(find.byTooltip('播放'), findsNothing);
    expect(player.now, isNull);
    expect(player.mediaItem.value, isNull);
    expect(find.byType(NowPlaying), findsNothing);
  });
}
