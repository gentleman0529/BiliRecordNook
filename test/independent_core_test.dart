import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_music_next/bili_client.dart';
import 'package:bili_music_next/lyrics.dart';
import 'package:bili_music_next/main.dart';
import 'package:bili_music_next/music_library.dart';
import 'package:bili_music_next/music_panels.dart';
import 'package:bili_music_next/music_player.dart';
import 'package:bili_music_next/music_screens.dart';
import 'package:bili_music_next/shuffle_cycle.dart';
import 'package:bili_music_next/track.dart';

const track = Track(
  video: 'BV17x411w7KC',
  part: '1700',
  aid: 170001,
  title: '第一首',
);

class _MemoryPreferences implements SharedPreferencesAsync {
  final values = <String, Object>{};

  @override
  Future<String?> getString(String key) async => values[key] as String?;

  @override
  Future<bool?> getBool(String key) async => values[key] as bool?;

  @override
  Future<void> setString(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> setBool(String key, bool value) async {
    values[key] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _IdlePlayer implements MusicPlayer {
  _IdlePlayer([this.now]);
  int toggleCount = 0;
  Track? roamingSeed;

  @override
  final changed = ValueNotifier<int>(0);
  @override
  Track? now;
  @override
  int get quality => 30280;
  @override
  bool get findingMusic => false;
  @override
  String? get roamNotice => null;
  @override
  bool get roaming => roamingSeed != null;
  @override
  Future<void> startRoaming(Track seed) async {
    roamingSeed = seed;
    now = seed;
    changed.value++;
  }

  @override
  bool get playing => false;
  @override
  bool get loading => false;
  @override
  String? get error => null;
  @override
  Duration get length => const Duration(minutes: 3);
  @override
  Duration get position => Duration.zero;
  @override
  Stream<Duration> get positions => const Stream.empty();
  @override
  int get actualQuality => 0;
  @override
  PlayMode get mode => PlayMode.sequence;
  @override
  DateTime? get sleepUntil => null;
  @override
  void restoreQueue() {}
  @override
  Future<void> toggle() async => toggleCount++;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final target in ['search', 'favorites', 'history', 'roam']) {
    testWidgets('空闲组件入口 $target', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        platform,
        (call) async => call.method == 'takeWidgetDestination' ? target : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(platform, null));
      final api = BiliClient(
        client: MockClient((_) async => http.Response('', 404)),
      );
      final model = AppModel(
        _IdlePlayer(),
        MusicLibrary(_MemoryPreferences()),
        api,
      );
      await tester.pumpWidget(MusicApp(model: model));
      await tester.pumpAndSettle();
      if (target == 'favorites' || target == 'history') {
        expect(
          tester.widget<LibraryTracks>(find.byType(LibraryTracks)).list,
          target == 'favorites' ? LibraryList.favorites : LibraryList.history,
        );
      } else {
        expect(find.byType(SearchBar), findsOneWidget);
      }
    });
  }

  testWidgets('收藏单曲和详情接管漫游队列，下一首只在收藏内播放', (tester) async {
    const other = Track(video: 'BVother', part: '123', title: '收藏第二首');
    final library = MusicLibrary(_MemoryPreferences());
    await library.import(const LibraryData(favorites: [track, other]));
    final pending = Completer<http.Response>();
    var requests = 0;
    final api = BiliClient(
      client: MockClient((request) async {
        if (request.url.path.endsWith('/related')) {
          requests++;
          return pending.future;
        }
        return http.Response('', 404);
      }),
    );
    final player = MusicPlayer(api: api, library: library);
    final model = AppModel(player, library, api);
    await player.startRoaming(track);
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryTracks(model: model, list: LibraryList.favorites),
      ),
    );
    final rows = find.byType(SongRow);
    tester.widget<SongRow>(rows.last).onPlay();
    await tester.pumpAndSettle();
    expect(player.roaming, isFalse);
    expect(player.now, other);
    expect(player.items, [track, other]);
    await player.skipToNext();
    expect(player.now, track);
    expect(requests, 2);

    await player.startRoaming(track);
    await tester.pumpAndSettle();
    tester.widget<SongRow>(rows.first).onDetails();
    pending.complete(
      http.Response(
        '{"code":0,"data":[{"bvid":"BVlate","title":"late","tid":31}]}',
        200,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsOneWidget);
    expect(player.roaming, isFalse);
    expect(player.items, [track, other]);
    expect(player.now, track);
    expect(requests, 4);
    await player.skipToNext();
    expect(player.now, other);
  });
  testWidgets('漫游立即请求推荐，手动切歌复用请求，换歌单丢弃迟到的推荐', (tester) async {
    final requests = <Completer<http.Response>>[];
    final api = BiliClient(
      client: MockClient((request) async {
        if (!request.url.path.endsWith('/related')) {
          return http.Response('', 404);
        }
        final reply = Completer<http.Response>();
        requests.add(reply);
        return reply.future;
      }),
    );
    final library = MusicLibrary(_MemoryPreferences());
    final player = MusicPlayer(api: api, library: library);
    await player.startRoaming(track);
    expect(requests, hasLength(1));
    final skip = player.skipToNext();
    requests.first.complete(
      http.Response(
        jsonEncode({
          'code': 0,
          'data': [
            {'bvid': track.video, 'title': 'seed'},
            {'bvid': 'BVnext', 'title': 'next', 'tid': 31},
            {'bvid': 'BVnext', 'title': 'duplicate'},
          ],
        }),
        200,
      ),
    );
    await skip;
    expect(player.now?.video, 'BVnext');
    expect(player.items, hasLength(2));
    // Both the current song and the original anchor contribute to refill.
    expect(requests, hasLength(3));
    await player.playList([track]);
    requests[1].complete(http.Response('{"code":0,"data":[]}', 200));
    requests.last.complete(
      http.Response(
        '{"code":0,"data":[{"bvid":"BVlate","title":"late","tid":31}]}',
        200,
      ),
    );
    await tester.pump();
    expect(player.roaming, isFalse);
    expect(player.items.single.video, track.video);
  });

  testWidgets('搜索显示收藏数，详情显示收藏数和可展开的 B 站评论', (tester) async {
    var commentRequests = 0;
    final api = BiliClient(
      client: MockClient((request) async {
        if (request.url.path == '/x/v2/reply/wbi/main') commentRequests++;
        final data = switch (request.url.path) {
          '/x/frontend/finger/spi' => {},
          '/x/web-interface/nav' => {
            'wbi_img': {
              'img_url':
                  'https://example.test/01234567890123456789012345678901.png',
              'sub_url':
                  'https://example.test/01234567890123456789012345678901.png',
            },
          },
          '/x/web-interface/wbi/search/type' => {
            'result': [
              {'bvid': track.video, 'title': track.title, 'favorites': 25000},
            ],
          },
          '/x/web-interface/view' => {
            'stat': {'favorite': 25000},
          },
          '/x/v2/reply/wbi/main' => {
            'replies': [
              {
                'rpid': 1,
                'member': {'uname': '评论用户'},
                'content': {'message': '评论内容'},
              },
            ],
            'cursor': {'is_end': true},
          },
          _ => throw StateError(request.url.toString()),
        };
        return http.Response.bytes(
          utf8.encode(jsonEncode({'code': 0, 'data': data})),
          200,
        );
      }),
    );
    final model = AppModel(
      _IdlePlayer(track),
      MusicLibrary(_MemoryPreferences()),
      api,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: TrackSearch(model: model)),
      ),
    );
    await tester.enterText(find.byType(EditableText), '歌曲名称');
    await tester.tap(find.byTooltip('搜索'));
    await tester.pumpAndSettle();
    expect(find.text('收藏 2.5万'), findsOneWidget);
    await tester.tap(find.text(track.title));
    await tester.pumpAndSettle();
    expect(find.text('收藏 2.5万'), findsOneWidget);
    expect(find.text('评论内容'), findsOneWidget);
    final all = find.text('查看全部评论');
    await tester.ensureVisible(all);
    await tester.tap(all);
    await tester.pumpAndSettle();
    expect(find.byTooltip('关闭评论'), findsOneWidget);
    expect(commentRequests, 1);
  });

  testWidgets('歌单多选可批量转移到我喜欢的音乐并保存两边的变化', (tester) async {
    const second = Track(video: 'second', title: '第二首要转移');
    const stays = Track(video: 'stays', title: '保留在原歌单');
    final preferences = _MemoryPreferences();
    final library = MusicLibrary(preferences);
    await library.toggleFavorite(track);
    await library.addPlaylist('音乐', tracks: [track, stays, second]);
    final id = library.data.playlists.single.id;
    final api = BiliClient(
      client: MockClient((_) async => http.Response('', 404)),
    );
    final model = AppModel(_IdlePlayer(), library, api);
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryTracks(model: model, list: LibraryList.named, id: id),
      ),
    );
    expect(find.text('批量转移'), findsNothing);
    await tester.tap(find.byTooltip('歌单选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('批量转移'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(track.title));
    await tester.tap(find.text(second.title));
    await tester.pumpAndSettle();
    expect(find.text('批量转移'), findsNothing);
    await tester.tap(find.byTooltip('歌单选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('批量转移'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我喜欢的音乐'));
    await tester.pumpAndSettle();
    final reopened = MusicLibrary(preferences);
    await reopened.initialize();
    expect(reopened.data.favorites.map((item) => item.key), [
      second.key,
      track.key,
    ]);
    expect(reopened.data.playlists.single.tracks.map((item) => item.key), [
      stays.key,
    ]);

    expect(await reopened.fileTracks([second], targetId: id, move: true), 1);
    expect(reopened.data.favorites.map((item) => item.key), [track.key]);
    expect(reopened.data.playlists.single.tracks.map((item) => item.key), [
      second.key,
      stays.key,
    ]);
  });
  testWidgets('离线缓存菜单扫描去重、保存拖动顺序并批量移除', (tester) async {
    final preferences = _MemoryPreferences();
    final library = MusicLibrary(preferences);
    final api = BiliClient(
      client: MockClient((_) async => http.Response('', 404)),
    );
    final model = AppModel(_IdlePlayer(), library, api);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(platform, (call) async {
      expect(call.method, 'scanLocalAudio');
      return [
        {
          'uri': 'content://media/tree/music/document/a',
          'title': '本地歌曲甲',
          'bytes': 300,
        },
        {
          'uri': 'content://media/tree/music/document/b',
          'title': '本地歌曲乙',
          'bytes': 400,
        },
      ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(platform, null));
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryTracks(model: model, list: LibraryList.downloads),
      ),
    );
    for (var pass = 0; pass < 2; pass++) {
      await tester.tap(find.byTooltip('离线缓存选项'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('扫描本地文件'));
      await tester.pumpAndSettle();
    }
    expect(library.cached.map((item) => item.track.title), ['本地歌曲甲', '本地歌曲乙']);

    await tester.tap(find.byTooltip('离线缓存选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('调整顺序'));
    await tester.pumpAndSettle();
    final handles = find.byType(ReorderableDragStartListener);
    final from = tester.getCenter(handles.last);
    final to = tester.getCenter(handles.first);
    final drag = await tester.startGesture(from);
    for (var step = 1; step <= 5; step++) {
      await drag.moveTo(Offset.lerp(from, to, step / 5)!);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await drag.up();
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final reopened = MusicLibrary(preferences);
    await reopened.initialize();
    expect(reopened.cached.map((item) => item.track.title), ['本地歌曲乙', '本地歌曲甲']);

    await tester.tap(find.byTooltip('离线缓存选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('批量删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('全选'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除所选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(library.cached, isEmpty);
  });

  testWidgets('加入音乐歌单时新歌排在最前，已有条目保留原顺序', (tester) async {
    const older = Track(video: 'older', title: '旧歌曲一');
    const oldest = Track(video: 'oldest', title: '旧歌曲二');
    const another = Track(video: 'another', title: '新歌曲二');
    final library = MusicLibrary(_MemoryPreferences());
    await library.addPlaylist('音乐', tracks: [older, oldest]);
    final api = BiliClient(
      client: MockClient((_) async => http.Response('', 404)),
    );
    final model = AppModel(_IdlePlayer(), library, api);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => addTracksToPlaylist(context, model, [
                track,
                older,
                another,
                track,
              ]),
              child: const Text('加入歌单'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('加入歌单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('音乐'));
    await tester.pumpAndSettle();
    expect(library.data.playlists.single.tracks, [
      track,
      another,
      older,
      oldest,
    ]);
  });
  testWidgets('播放页点红心后新收藏排在第一，重开曲库仍保持顺序', (tester) async {
    const older = Track(video: 'old', title: '较早收藏');
    final preferences = _MemoryPreferences();
    final library = MusicLibrary(preferences);
    await library.toggleFavorite(older);
    final api = BiliClient(
      client: MockClient((_) async => http.Response('', 404)),
    );
    final model = AppModel(_IdlePlayer(track), library, api);
    await tester.pumpWidget(MusicApp(model: model));
    await tester.tap(find.text(track.title).last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('收藏'));
    await tester.pumpAndSettle();
    expect(library.data.favorites.map((item) => item.key), [
      track.key,
      older.key,
    ]);

    final reopened = MusicLibrary(preferences);
    await reopened.initialize();
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryTracks(
          model: AppModel(_IdlePlayer(), reopened, api),
          list: LibraryList.favorites,
        ),
      ),
    );
    expect(
      tester.getTopLeft(find.text(track.title)).dy,
      lessThan(tester.getTopLeft(find.text(older.title)).dy),
    );
  });
  testWidgets('已登录账号在设置和账号页显示昵称与头像', (tester) async {
    final api = BiliClient(
      client: MockClient((request) async {
        expect(request.url.path, '/x/web-interface/nav');
        return http.Response.bytes(
          utf8.encode(
            '{"code":0,"data":{"isLogin":true,"uname":"听歌用户","face":"//i0.hdslb.com/avatar.png"}}',
          ),
          200,
        );
      }),
    )..sessionCookie = 'test-session';
    final model = AppModel(
      _IdlePlayer(),
      MusicLibrary(_MemoryPreferences()),
      api,
    );
    await model.restore();
    expect((await model.refreshBiliProfile())?.name, '听歌用户');
    await tester.pumpWidget(MusicApp(model: model));
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('听歌用户'), findsOneWidget);
    final avatar = find.byWidgetPredicate(
      (widget) =>
          widget is Image &&
          widget.image is NetworkImage &&
          (widget.image as NetworkImage).url ==
              'https://i0.hdslb.com/avatar.png',
    );
    expect(avatar, findsOneWidget);
    await tester.tap(find.text('听歌用户'));
    await model.refreshBiliProfile();
    await tester.pumpAndSettle();
    expect(find.text('听歌用户'), findsOneWidget);
    expect(avatar, findsOneWidget);
  });

  test('同音源关联可恢复、随机播放优先常用版本，解除后可独立播放', () async {
    const alternate = Track(video: 'alternate', title: '同一录音');
    final preferences = _MemoryPreferences();
    final library = MusicLibrary(preferences);
    await library.linkSources(track, alternate);
    final restored = MusicLibrary(preferences);
    await restored.initialize();
    int choose(List<Track> tracks) => ShuffleCycle(random: Random(1)).choose(
      tracks,
      counts: {},
      lastPlayed: {},
      now: DateTime(2026),
      sourceKey: restored.sourceKey,
    );
    expect(choose([alternate, track]), 1);
    expect(choose([alternate]), 0);
    await restored.unlinkSource(track);
    expect(restored.sourceKey(alternate), alternate.key);
  });
  testWidgets('歌单里的迷你播放栏按内容取高，标题与封面居中', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 792);
    addTearDown(tester.view.reset);
    const current = Track(video: 'v', title: '当前播放的歌曲', author: '歌手');
    final player = _IdlePlayer(current);
    final model = AppModel(
      player,
      MusicLibrary(_MemoryPreferences()),
      BiliClient(),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryTracks(model: model, list: LibraryList.favorites),
      ),
    );
    final bar = tester.getRect(find.byType(MiniPlayer));
    expect(bar.height, inInclusiveRange(48, 80));
    expect(bar.bottom, 792);
    final feedback = find.descendant(
      of: find.byType(MiniPlayer),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is InkWell && widget.splashFactory == NoSplash.splashFactory,
      ),
    );
    expect(tester.getRect(feedback), bar);
    await tester.tap(find.byTooltip('播放'));
    await tester.pumpAndSettle();
    expect(player.toggleCount, 1);
    expect(find.byType(NowPlaying), findsNothing);
    final cover = tester.getRect(find.byType(Cover));
    final title = tester.getRect(find.text(current.title));
    expect(title.center.dy, inInclusiveRange(cover.top, cover.bottom));
    expect(
      tester.getCenter(find.byTooltip('下一首')).dy,
      closeTo(cover.center.dy, 1),
    );
  });

  testWidgets('慢网搜索只提交一次，清空后忽略迟到的结果，下次可以重新搜索', (tester) async {
    final response = Completer<http.Response>();
    var calls = 0;
    final api = BiliClient(
      client: MockClient((_) async {
        calls++;
        return response.future;
      }),
    );
    final model = AppModel(
      _IdlePlayer(),
      MusicLibrary(_MemoryPreferences()),
      api,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: TrackSearch(model: model)),
      ),
    );
    Future<void> search() async {
      await tester.enterText(find.byType(EditableText), track.video);
      await tester.tap(find.byTooltip('搜索'));
      await tester.pump();
    }

    await search();
    await tester.tap(find.byTooltip('搜索'));
    await tester.pump();
    expect(calls, 1);
    await tester.tap(find.byTooltip('清空输入'));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    response.complete(http.Response('temporarily unavailable', 503));
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsNothing);
    expect(find.text('输入关键词或 B 站投稿编号'), findsOneWidget);
    await search();
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('重试'), findsOneWidget);
  });

  test('整条投稿只命中已确认的默认分 P 缓存，更新与重启保留关联', () async {
    final dir = await Directory.systemTemp.createTemp('music-parts-');
    addTearDown(() => dir.delete(recursive: true));
    final preferences = _MemoryPreferences();
    final library = MusicLibrary(preferences);
    const video = Track(video: 'BV1', title: '合集');
    const first = Track(video: 'BV1', part: '10', title: '第一首');
    const second = Track(video: 'BV1', part: '20', title: '第二首');
    Future<LocalAudio> cache(
      Track track,
      String name, {
      bool firstPart = false,
    }) async {
      final file = await File('${dir.path}/$name').create();
      return LocalAudio(track, file.path, 30280, 0, isDefaultPart: firstPart);
    }

    await library.storeFile(await cache(second, 'second'));
    expect(library.localFile(video), isNull);
    await library.storeFile(await cache(first, 'first', firstPart: true));
    await library.storeFile(await cache(first, 'replacement'));
    final reopened = MusicLibrary(preferences);
    await reopened.initialize();
    expect(reopened.localFile(video)?.path, reopened.localFile(first)?.path);
    expect(reopened.localFile(video)?.track.key, first.key);
    expect(reopened.localFile(second)?.track.key, second.key);
    expect(await File('${dir.path}/first').exists(), isFalse);
  });

  test('播放历史与队列一起保存，监听器追加的收藏在重开后仍存在', () async {
    final preferences = _MemoryPreferences();
    final library = MusicLibrary(preferences);
    late Future<void> favoriteWrite;
    void favoriteOnPlay() {
      library.removeListener(favoriteOnPlay);
      favoriteWrite = library.toggleFavorite(track);
    }

    library.addListener(favoriteOnPlay);
    await library.recordPlay(track, queue: [track]);
    await favoriteWrite;
    final reopened = MusicLibrary(preferences);
    await reopened.initialize();
    expect(reopened.isFavorite(track), isTrue);
    expect(reopened.data.history.single.key, track.key);
    expect(reopened.data.queue.single.key, track.key);
    expect(reopened.data.playCounts[track.key], 1);
  });

  test('旧版导入保留收藏顺序及分 P，导出不携带账号凭据', () {
    final first = {
      'id': track.video,
      'cid': '1700',
      'title': '最近收藏',
      'artist': {'name': 'UP 主'},
    };
    final second = {'id': track.video, 'cid': '1701', 'title': '更早收藏'};
    final legacy = jsonEncode({
      'favorites': jsonEncode([first, second]),
      'current_queue': jsonEncode([second, first]),
      'play_history': jsonEncode([second]),
      'user_playlists_enhanced': jsonEncode([
        {'id': 'a', 'name': '歌单'},
      ]),
      'playlist_songs_a': jsonEncode([first, second]),
      'cookies': 'ignored credential',
    });
    final data = LibraryData.decode(legacy);
    expect(data.favorites.map((item) => item.title), ['最近收藏', '更早收藏']);
    expect(data.favorites.map((item) => item.part), ['1700', '1701']);
    expect(data.queue.map((item) => item.part), ['1701', '1700']);
    expect(data.history.single.part, '1701');
    expect(data.playlists.single.tracks.map((item) => item.part), [
      '1700',
      '1701',
    ]);
    final portable = data.encode();
    expect(portable, isNot(contains('ignored credential')));
    expect(LibraryData.decode(portable).favorites.first.author, 'UP 主');
    expect(() => LibraryData.decode('{}'), throwsFormatException);
  });

  test('随机一轮不重复，新轮首曲避开上一首', () {
    final mix = ShuffleCycle(random: Random(42));
    final tracks = List.generate(8, (i) => Track(video: 'v$i', title: '曲目 $i'));
    int next(int current) => mix.choose(
      tracks,
      current: current,
      counts: {},
      lastPlayed: {},
      now: DateTime(2026, 12, 1),
    );
    var last = -1;
    final round = <int>[];
    for (var i = 0; i < tracks.length; i++) {
      last = next(last);
      round.add(last);
    }
    expect(round.toSet().length, tracks.length);
    expect(next(last), isNot(last));
  });

  test('重复队列项不会使随机轮次跨轮连播同一分 P', () {
    const a = Track(video: 'v', part: '1', title: '第一段');
    const b = Track(video: 'v', part: '2', title: '第二段');
    const c = Track(video: 'w', title: '另一首');
    final cycle = ShuffleCycle(random: Random(42));
    final tracks = [a, a, b, c, c];
    int pick(List<Track> list, int current) => cycle.choose(
      list,
      current: current,
      counts: {a.key: -1},
      lastPlayed: {},
      now: DateTime(2026),
    );
    var previous = -1;
    for (var round = 0; round < 20; round++) {
      final heard = <String>{};
      for (var i = 0; i < 3; i++) {
        final index = pick(tracks, previous);
        if (previous >= 0) {
          expect(tracks[index].key, isNot(tracks[previous].key));
        }
        heard.add(tracks[index].key);
        previous = index;
      }
      expect(heard, {a.key, b.key, c.key});
    }
    expect(pick([], -1), -1);
    expect(pick([a, a], 1), 1);
    expect(pick([a, b], 0), 1);
  });

  test('歌词支持多重时间标签、偏移和毫秒', () {
    final rows = TrackLyrics.parse('[offset:-200]\n[00:03.30][00:09.8]合唱');
    expect(rows.map((item) => item.start.inMilliseconds), [3100, 9600]);
    expect(rows.map((item) => item.text), ['合唱', '合唱']);
  });

  test('按分 P 获取人工字幕，并保留字幕时间轴', () async {
    final client = MockClient((request) async {
      if (request.url.host == 'api.bilibili.com') {
        expect(request.url.queryParameters['cid'], track.part);
        return http.Response(
          '{"code":0,"data":{"subtitle":{"subtitles":['
          '{"lan":"ai-zh","subtitle_url":"//aisubtitle.hdslb.com/ai"},'
          '{"lan":"zh-CN","subtitle_url":"//subtitle.hdslb.com/manual"}]}}}',
          200,
        );
      }
      expect(request.url.path, '/manual');
      expect(request.headers.containsKey('Cookie'), isFalse);
      return http.Response.bytes(
        utf8.encode(
          '{"body":[{"from":3.5,"content":"第二句"},{"from":1.25,"content":"第一句"}]}',
        ),
        200,
      );
    });
    final result = await TrackLyrics.fetch(
      track,
      BiliClient(client: client),
      client: client,
    );
    expect(result.source, 'B 站投稿字幕');
    expect(result.timed.map((line) => line.start.inMilliseconds), [1250, 3500]);
    expect(result.timed.first.text, '第一句');
  });

  test('官方 EP 标题可以按歌名查找，同名而时长不合的版本会被排除', () async {
    const song = Track(
      video: 'v',
      part: '1',
      title: '《游戏》角色 EP | 曲名',
      author: '官方账号',
      seconds: 200,
    );
    var ambiguous = false;
    final client = MockClient((request) async {
      if (request.url.host == 'api.bilibili.com') {
        return http.Response('{"code":0,"data":{}}', 200);
      }
      expect(request.url.queryParameters, {'track_name': '曲名'});
      return http.Response.bytes(
        utf8.encode(
          jsonEncode([
            {
              'trackName': '曲名',
              'artistName': '另一歌手',
              'duration': 235,
              'plainLyrics': '错误版本',
            },
            {
              'trackName': '曲名',
              'artistName': '原唱',
              'duration': 201,
              'syncedLyrics': '[00:01.12]正确版本',
            },
            if (ambiguous)
              {
                'trackName': '曲名',
                'artistName': '翻唱',
                'duration': 202,
                'plainLyrics': '同名翻唱',
              },
          ]),
        ),
        200,
      );
    });
    final bili = BiliClient(client: client);
    final result = await TrackLyrics.fetch(song, bili, client: client);
    expect(result.source, 'LRCLIB');
    expect(result.timed.single.text, '正确版本');
    ambiguous = true;
    final unclear = await TrackLyrics.fetch(song, bili, client: client);
    expect(unclear.timed, isEmpty);
    expect(unclear.plain, isEmpty);
  });

  test('B 站 API 保留分 P 并按设置选音质', () async {
    final api = BiliClient(
      client: MockClient((request) async {
        final json = switch (request.url.path) {
          '/x/web-interface/view' => {
            'bvid': track.video,
            'aid': track.aid,
            'title': '多 P 投稿',
            'owner': {'name': 'UP'},
            'pages': [
              {'cid': 1700, 'part': '第一段', 'duration': 50},
              {'cid': 1701, 'part': '第二段', 'duration': 60},
            ],
          },
          '/x/player/playurl' => {
            'dash': {
              'audio': [
                {'id': 30280, 'baseUrl': 'https://audio.test/high'},
                {'id': 30232, 'baseUrl': 'https://audio.test/standard'},
              ],
            },
          },
          _ => throw StateError(request.url.toString()),
        };
        return http.Response.bytes(
          utf8.encode(jsonEncode({'code': 0, 'data': json})),
          200,
        );
      }),
    );
    final pages = await api.search(track.video);
    expect(pages.map((section) => section.part), ['1700', '1701']);
    final audio = await api.audio(pages.last, quality: 30232);
    expect(audio, (Uri.parse('https://audio.test/standard'), 30232));
  });

  testWidgets('Material 歌曲行分开播放和详情触发区', (tester) async {
    final events = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SongRow(
            track: track,
            index: 0,
            onActions: () => events.add('actions'),
            onPlay: () => events.add('play'),
            onDetails: () => events.add('detail'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('1'));
    await tester.tap(find.text('第一首'));
    expect(events, ['play', 'detail']);
  });

  testWidgets('漫游卡片进入详情，切歌后再点卡片沿用当前漫游', (tester) async {
    final library = MusicLibrary(_MemoryPreferences());
    await library.import(const LibraryData(history: [track]));
    final player = _IdlePlayer();
    final model = AppModel(
      player,
      library,
      BiliClient(client: MockClient((_) async => http.Response('', 404))),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryScreen(model: model, onSearch: () => fail('意外进入搜索')),
      ),
    );
    await tester.tap(find.text('漫游'));
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsOneWidget);
    expect(player.roamingSeed, track);
    await tester.pageBack();
    await tester.pumpAndSettle();
    const next = Track(video: 'BVnext', title: '漫游第二首');
    player.now = next;
    player.changed.value++;
    await tester.pump();
    await tester.tap(find.text(next.title));
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsOneWidget);
    expect(player.now, next);
    expect(player.roamingSeed, track);
    expect(player.toggleCount, 0);
  });

  testWidgets('漫游卡片使用最近播放作为起点，并保留历史入口和手动主题', (tester) async {
    final settings = _MemoryPreferences();
    final library = MusicLibrary(settings);
    final player = _IdlePlayer();
    final api = BiliClient(
      client: MockClient((_) async => http.Response('', 404)),
    );
    final model = AppModel(player, library, api);
    await model.restore();
    await library.import(const LibraryData(history: [track]));
    await tester.pumpWidget(MusicApp(model: model));
    expect(find.text('最近播放'), findsOneWidget);
    expect(find.text('漫游'), findsOneWidget);
    await tester.tap(find.byTooltip('开始漫游'));
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsNothing);
    expect(player.roamingSeed, track);
    expect(model.palette, MusicPalette.coral);

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('主题配色'));
    await tester.pumpAndSettle();
    expect(find.byType(RadioListTile<MusicPalette>), findsNWidgets(5));
    await tester.tap(find.text('松石绿'));
    await tester.pumpAndSettle();
    expect(model.palette, MusicPalette.teal);

    await tester.tap(find.text('深色模式'));
    await tester.pumpAndSettle();
    final context = tester.element(find.text('主题配色'));
    expect(Theme.of(context).brightness, Brightness.light);

    final reopened = AppModel(player, library, api);
    await reopened.restore();
    expect(reopened.palette, MusicPalette.teal);
    expect(reopened.themeMode, ThemeMode.light);
  });

  testWidgets('B 站收藏夹导入后同步复用歌单，并保留本地歌曲', (tester) async {
    var syncRun = 0;
    final api = BiliClient(
      client: MockClient((request) async {
        expect(request.headers['cookie'], 'SESSDATA=fixture');
        final data = switch (request.url.path) {
          '/x/web-interface/nav' => {'isLogin': true, 'mid': 101},
          '/x/v3/fav/folder/created/list-all' => {
            'list': [
              {'id': 42, 'title': '我的 B 站收藏夹', 'media_count': 2},
            ],
          },
          '/x/v3/fav/folder/collected/list' => {
            'list': [
              {'id': 84, 'title': '收藏别人的歌单', 'media_count': 1},
            ],
            'has_more': false,
          },
          '/x/v3/fav/resource/list' => {
            'medias': [
              {'bvid': track.video, 'title': track.title},
              if (++syncRun > 1) {'bvid': 'extra', 'title': '第二首'},
            ],
            'has_more': false,
          },
          _ => throw StateError(request.url.toString()),
        };
        return http.Response.bytes(
          utf8.encode(jsonEncode({'code': 0, 'data': data})),
          200,
        );
      }),
    )..sessionCookie = 'SESSDATA=fixture';
    final library = MusicLibrary(_MemoryPreferences());
    final model = AppModel(_IdlePlayer(), library, api);
    await tester.pumpWidget(MusicApp(model: model));
    await tester.tap(find.text('B 站同步'));
    await tester.pumpAndSettle();
    expect(find.text('我的 B 站收藏夹'), findsOneWidget);
    expect(find.text('收藏别人的歌单'), findsOneWidget);
    final ownFolder = find.ancestor(
      of: find.text('我的 B 站收藏夹'),
      matching: find.byType(ListTile),
    );
    await tester.tap(find.descendant(of: ownFolder, matching: find.text('导入')));
    await tester.pumpAndSettle();

    final first = library.data.playlists.single;
    expect(first.id, 'bili-favorite:101:42');
    expect(first.tracks.map((song) => song.title), [track.title]);
    await library.savePlaylist(
      NamedPlaylist(first.id, '我重命名的歌单', [
        ...first.tracks,
        const Track(video: 'local', title: '本地手动添加'),
      ]),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: ownFolder, matching: find.text('同步')));
    await tester.pumpAndSettle();

    final synced = library.data.playlists.single;
    expect(synced.id, first.id);
    expect(synced.name, '我重命名的歌单');
    expect(synced.tracks.map((song) => song.title), [
      track.title,
      '本地手动添加',
      '第二首',
    ]);
  });

  test('收藏夹第二页失败时不会返回不完整的同步结果', () async {
    final api = BiliClient(
      client: MockClient((request) async {
        final first = request.url.queryParameters['pn'] == '1';
        return http.Response(
          jsonEncode(
            first
                ? {
                    'code': 0,
                    'data': {
                      'medias': [
                        {'bvid': track.video, 'title': 'Test'},
                      ],
                      'has_more': true,
                    },
                  }
                : {'code': -412, 'message': 'Retry'},
          ),
          200,
        );
      }),
    );
    await expectLater(api.favoriteFolder('42'), throwsA(isA<BiliException>()));
  });

  testWidgets('导入音乐库确认旧版备份数量后才写入', (tester) async {
    final api = BiliClient(
      client: MockClient((_) async => http.Response('', 404)),
    );
    final library = MusicLibrary(_MemoryPreferences());
    final model = AppModel(_IdlePlayer(), library, api);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(platform, (call) async {
      if (call.method == 'takeWidgetDestination') return null;
      expect(call.method, 'importLibrary');
      return jsonEncode({
        'favorites': jsonEncode([
          {'id': track.video, 'cid': track.part, 'title': track.title},
        ]),
        'play_history': '[]',
      });
    });
    addTearDown(() => messenger.setMockMethodCallHandler(platform, null));
    await tester.pumpWidget(MusicApp(model: model));
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    final importItem = find.text('导入音乐库');
    await tester.scrollUntilVisible(
      importItem,
      180,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(importItem);
    await tester.pumpAndSettle();
    expect(find.textContaining('备份包含 1 首收藏'), findsOneWidget);
    expect(library.data.favorites, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, '导入'));
    await tester.pumpAndSettle();
    expect(library.data.favorites.single.part, track.part);
  });

  for (final viewport in [
    const Size(280, 560),
    const Size(360, 792),
    const Size(640, 360),
    const Size(600, 600),
    const Size(960, 600),
  ]) {
    testWidgets('${viewport.width}×${viewport.height} 导航和播放控件适配', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = viewport;
      addTearDown(tester.view.reset);
      final api = BiliClient(
        client: MockClient((_) async => http.Response('', 404)),
      );
      final player = _IdlePlayer(track);
      final model = AppModel(player, MusicLibrary(_MemoryPreferences()), api);

      await tester.pumpWidget(MusicApp(model: model));
      final wide = viewport.width >= 600;
      expect(
        find.byType(wide ? NavigationRail : NavigationBar),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(find.text(track.title));
      await tester.pumpAndSettle();
      expect(find.byType(NowPlaying), findsOneWidget);
      expect(find.byTooltip('上一首'), findsOneWidget);
      expect(find.byTooltip('下一首'), findsOneWidget);
      if (wide) {
        final art = tester.getCenter(find.byType(Cover));
        final previous = tester.getCenter(find.byTooltip('上一首'));
        expect(art.dx, lessThan(previous.dx));
        expect(previous.dy, inInclusiveRange(0, viewport.height));
      }
      expect(tester.takeException(), isNull);
    });
  }
}
