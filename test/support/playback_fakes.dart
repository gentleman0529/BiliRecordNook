import 'dart:async';

import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

class TestPreferences implements SharedPreferencesAsync {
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

class TestAudio implements AudioPlayer {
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
