import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:bili_music_next/bili_client.dart';
import 'package:bili_music_next/music_library.dart';
import 'package:bili_music_next/music_player.dart';
import 'package:bili_music_next/music_screens.dart';
import 'package:bili_music_next/roam_engine.dart';
import 'package:bili_music_next/roam_preferences.dart';
import 'package:bili_music_next/track.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/playback_fakes.dart';

Track song(String id, {String? title, String? author}) => Track(
  video: id,
  title: title ?? '曲目 $id',
  author: author ?? '作者 $id',
  part: '1',
  seconds: 210,
);

class _Api extends BiliClient {
  final calls = <String>[];
  Future<List<Track>> Function(Track) response = (_) async => [];
  @override
  Future<List<Track>> related(Track track) {
    calls.add(track.video);
    return response(track);
  }

  @override
  Future<Track> resolve(Track track) async => track;
  @override
  Future<(Uri, int)> audio(Track track, {required int quality}) async =>
      (Uri.parse('https://example.invalid/audio'), quality);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestPreferences store;
  late MusicLibrary library;
  late MusicPlayer player;
  late _Api api;
  late TestAudio audio;
  final seed = song('seed', title: '春夜钢琴曲');
  final next = song('next');
  Future<void> open() async {
    library = MusicLibrary(store);
    await library.initialize();
    audio = TestAudio();
    api = _Api();
    player = MusicPlayer(api: api, library: library, audio: audio);
    player.restoreQueue();
  }

  Future<void> settled() async {
    for (var i = 0; player.findingMusic && i < 50; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(player.findingMusic, isFalse);
  }

  setUp(() async {
    store = TestPreferences();
    await open();
  });
  test('相关投稿只接收音乐分区，排除缺少分区、非音乐和无效标题', () async {
    final client = BiliClient(
      client: MockClient(
        (request) async => http.Response(
          jsonEncode({
            'code': 0,
            'data': [
              {'bvid': 'a', 'title': 'song', 'tid': '31'},
              {'bvid': 'b', 'title': 'news', 'tid': 160},
              {'bvid': 'c', 'title': 'unknown'},
              {'bvid': 'd', 'title': '  ', 'tid': 3},
              {'bvid': 'e', 'title': 'music', 'tid': 3},
            ],
          }),
          200,
        ),
      ),
    );
    expect((await client.related(seed)).map((t) => t.video), ['a', 'e']);
  });
  test('相似与探索排序有别，收藏能提高同作者推荐的优先级', () async {
    final engine = RoamEngine(library, random: Random(3));
    final near = song('near', title: '春夜钢琴曲变奏');
    final far = song('far', title: '摇滚吉他', author: '乐队');
    Track pick(List<Track> choices) => engine
        .rank(
          candidates: choices,
          references: [seed],
          queue: [seed],
          current: seed,
        )
        .first;
    await library.roam.select(RoamStyle.similar);
    expect(pick([far, near]), near);
    await library.roam.select(RoamStyle.explore);
    expect(pick([near, far]), far);
    await library.update(favorites: [song('fav', author: '乐队')]);
    await library.roam.select(RoamStyle.balanced);
    expect(pick([song('other', title: '流行民谣'), far]), far);
  });
  test('相似模式保持起点风格，不让其他收藏主导相似度', () async {
    final engine = RoamEngine(library);
    final favorite = song('fav', title: '摇滚吉他', author: '摇滚乐队');
    final near = song('piano', title: '春夜钢琴曲变奏');
    final other = song('rock', title: '摇滚吉他', author: favorite.author);
    await library.update(favorites: [favorite]);
    await library.roam.select(RoamStyle.similar);
    final anchors = engine.anchors(seed);
    final picks = engine.rank(
      candidates: [other, near],
      references: anchors,
      queue: [seed],
      current: seed,
    );
    expect(picks.first, near);
    expect(engine.sources(next, anchors)[1], seed);
    expect(engine.sources(next, anchors)[1], seed);
  });

  test('重开随机漫游后，推荐耗尽不重播上一首', () async {
    player.mode = PlayMode.shuffle;
    api.response = (_) async => [next];
    await player.startRoaming(seed);
    await settled();
    await player.skipToNext();
    await settled();
    expect(player.now, next);
    await player.onTaskRemoved();
    await open();
    player.mode = PlayMode.shuffle;
    player.restoreQueue();
    await player.skipToNext();
    expect(player.now?.video, next.video);
    expect(audio.starts, isEmpty);
    expect(player.roamNotice, isNotNull);
  });

  test('排除历史、重复投稿和屏蔽项，同作者不连播', () async {
    final recent = song('recent');
    final hidden = song('hidden');
    await library.update(history: [recent]);
    await library.roam.hide(hidden);
    final engine = RoamEngine(library, random: Random(8));
    final results = engine.rank(
      candidates: [
        seed,
        hidden,
        recent,
        next,
        next,
        song('copy', author: next.author, title: next.title),
        song('a', author: '同作者'),
        song('b', author: '同作者'),
        song('c', author: '同作者'),
        song('d'),
        song('e'),
      ],
      references: [seed],
      queue: [seed],
      current: seed,
    );
    expect(results, hasLength(5));
    expect(results.map((t) => t.video), containsAll(['next', 'd', 'e']));
    expect(results.where((t) => t.author == '同作者').length, 2);
    expect(results.where((t) => t.video == 'next').length, 1);
    for (var i = 1; i < results.length; i++) {
      expect(results[i].author, isNot(results[i - 1].author));
    }
  });
  test('从正在听的歌曲进入漫游不中断，原收藏列表断点不被漫游进度覆盖', () async {
    await library.update(favorites: [seed, next]);
    await player.playList([seed, next], source: 'favorites');
    audio.position = const Duration(seconds: 78);
    await player.startRoaming(seed);
    await settled();
    expect(audio.starts, hasLength(1));
    expect(player.position.inSeconds, 78);
    await player.seek(const Duration(seconds: 92));
    await player.onTaskRemoved();
    await open();
    expect(player.roaming, isTrue);
    expect(player.position.inSeconds, 92);
    expect(library.data.listening.lists['favorites']!.position.inSeconds, 78);
  });

  test('两路并行，不足时换第三首，自动挑选不同作者', () async {
    await library.update(
      favorites: [
        song('same', author: seed.author),
        song('a'),
        song('b'),
      ],
    );
    final waiting = Completer<List<Track>>();
    api.response = (t) async {
      if (t.video == 'seed') return waiting.future;
      if (t.video == 'a') throw const BiliException('失败');
      return [next];
    };
    await player.startRoaming(seed);
    expect(api.calls, ['seed', 'a']);
    waiting.complete([seed]);
    await settled();
    expect(api.calls, ['seed', 'a', 'b']);
    expect(player.items, [seed, next]);
  });
  testWidgets('一条来源慢时，另一条有歌无需等待超时', (tester) async {
    await open();
    await library.update(favorites: [song('other')]);
    final slow = Completer<List<Track>>();
    api.response = (t) async => t == seed ? [next] : slow.future;
    await player.startRoaming(seed);
    await tester.pump(const Duration(milliseconds: 400));
    expect(player.items, [seed, next]);
    slow.complete([song('late')]);
    await tester.pump();
    expect(player.items, [seed, next]);
  });
  test('切歌复用补歌请求，暂停后推荐返回只排队不出声', () async {
    final delayed = Completer<List<Track>>();
    api.response = (_) => delayed.future;
    await player.startRoaming(seed);
    final skip = player.skipToNext();
    await player.pause();
    delayed.complete([next]);
    await skip;
    expect(player.items, [seed, next]);
    expect(api.calls, ['seed']);
    expect(player.now, seed);
    expect(audio.playing, isFalse);
    expect(library.roam.skipCount, 0);
  });
  test('推荐耗尽时不从第一首循环，换一批后能继续', () async {
    api.response = (_) async => [next];
    await player.startRoaming(seed);
    await settled();
    await player.skipToNext();
    await settled();
    await player.skipToNext();
    expect(player.now, next);
    expect(player.roamNotice, isNotNull);
    expect(audio.starts.length, 2);
    api.response = (_) async => [song('new')];
    await player.refreshRoam();
    await player.skipToNext();
    expect(player.now?.video, 'new');
  });
  test('更新推荐保留当前进度与手动插歌，失败保留旧队列', () async {
    api.response = (_) async => [next, song('old')];
    await player.startRoaming(seed);
    await settled();
    audio.position = const Duration(seconds: 42);
    final custom = song('manual');
    player.enqueue(custom, next: true);
    api.response = (_) async => [];
    await player.refreshRoam();
    expect(player.items, contains(next));
    api.response = (_) async => [song('fresh')];
    await player.refreshRoam();
    expect(player.items.map((t) => t.video), ['seed', 'manual', 'fresh']);
    expect(player.position.inSeconds, 42);
    expect(audio.starts.length, 1);
    expect(player.roamNotice, isNull);
  });
  test('切换推荐风格时旧请求失效，退出漫游后迟到推荐不回写', () async {
    final old = Completer<List<Track>>();
    api.response = (_) => old.future;
    await player.startRoaming(seed);
    api.response = (_) async => [next];
    await player.changeRoamStyle(RoamStyle.explore);
    old.complete([song('late')]);
    await Future<void>.delayed(Duration.zero);
    expect(player.items, [seed, next]);
    final refresh = Completer<List<Track>>();
    api.response = (_) => refresh.future;
    final fetching = player.refreshRoam();
    await player.playList([song('normal')]);
    refresh.complete([song('stale')]);
    await fetching;
    expect(player.items.single.video, 'normal');
    expect(player.roaming, isFalse);
  });
  test('不感兴趣与快速跳过分开保存，重开保留风格和进度，反馈可以清除', () async {
    await player.changeRoamStyle(RoamStyle.explore);
    api.response = (_) async => [next, song('more'), song('extra')];
    await player.startRoaming(seed);
    await settled();
    await player.dislikeCurrent();
    final skipped = player.now!;
    await player.skipToNext();
    await settled();
    final last = player.now!;
    await player.seek(const Duration(seconds: 64));
    await player.onTaskRemoved();
    expect(library.data.encode(), isNot(contains('roam_preferences')));
    await open();
    expect(player.now?.video, last.video);
    expect(player.position.inSeconds, 64);
    expect(player.roaming, isTrue);
    expect(audio.starts, isEmpty);
    expect(library.roam.style, RoamStyle.explore);
    expect(library.roam.hidden(seed), isTrue);
    expect(library.roam.skipped(skipped), isTrue);
    await player.clearRoamFeedback();
    await open();
    expect(library.roam.hiddenCount + library.roam.skipCount, 0);
    expect(library.roam.style, RoamStyle.explore);
  });
  testWidgets('在窄屏调整漫游风格不会开始播放', (tester) async {
    await open();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(280, 550);
    addTearDown(tester.view.reset);
    await library.update(favorites: [seed]);
    final model = AppModel(player, library, api);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibraryScreen(model: model, onSearch: () {}),
        ),
      ),
    );
    await tester.tap(find.byTooltip('漫游偏好'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('探索'));
    await tester.pumpAndSettle();
    expect(library.roam.style, RoamStyle.explore);
    expect(audio.starts, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
