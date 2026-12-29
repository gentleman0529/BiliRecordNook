import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import 'bili_client.dart';
import 'listening_state.dart';
import 'music_library.dart';
import 'shuffle_cycle.dart';
import 'track.dart';

const platform = MethodChannel('app.gentleman.bili_music_next/device');

enum PlayMode {
  sequence('列表循环'),
  shuffle('随机播放'),
  repeat('单曲循环');

  const PlayMode(this.label);
  final String label;
}

class MusicPlayer extends BaseAudioHandler {
  MusicPlayer({required this.api, required this.library, AudioPlayer? audio})
    : _audio = audio ?? AudioPlayer() {
    _audio.playbackEventStream.listen((_) => _publishPlayback());
    _audio.playerStateStream.listen((state) {
      final playingChanged = state.playing != _lastPlaying;
      if (playingChanged) {
        _lastPlaying = state.playing;
        _checkpointTimer?.cancel();
        if (state.playing) {
          _checkpointTimer = Timer.periodic(
            const Duration(seconds: 5),
            (_) => _persist(saveProgress()),
          );
        } else if (_hasSource && !loading) {
          _persist(saveProgress());
        }
        _publishPlayback();
      }
      if (playingChanged || _widgetSpinning != _lastWidgetSpinning) {
        _publishWidget();
      }
      if (state.processingState == ProcessingState.completed && !loading) {
        unawaited(_finished());
      }
    });
  }

  final BiliClient api;
  final MusicLibrary library;
  final AudioPlayer _audio;
  Timer? _checkpointTimer;
  Duration _pausedPosition = Duration.zero;
  String? _source;
  bool get _hasSource => _installedSource == _requestNumber;
  final _shuffle = ShuffleCycle();
  final changed = ValueNotifier<int>(0);
  final _backStack = <String>[];
  final _forwardStack = <String>[];
  final _downloading = <String, Track>{};
  Future<void> _sourceChanges = Future<void>.value();
  var _requestNumber = 0;
  var _installedSource = -1;
  var _lastPlaying = false;
  var _lastWidgetSpinning = false;
  var _desiredPlaying = false;
  var _completing = false;
  Timer? _sleepTimer;
  DateTime? sleepUntil;
  bool loading = false;
  bool roaming = false;
  Future<void>? _recommendations;
  Track? now;
  String? error;
  int actualQuality = 0;
  int quality = 30280;
  PlayMode mode = PlayMode.sequence;
  List<Track> _items = [];
  List<Track> get items => List.unmodifiable(_items);
  Stream<Duration> get positions => _audio.positionStream;
  Duration get position => _hasSource ? _audio.position : _pausedPosition;
  Duration get length =>
      (_hasSource ? _audio.duration : null) ??
      Duration(seconds: now?.seconds ?? 0);
  bool get playing => loading ? _desiredPlaying : _hasSource && _audio.playing;
  bool downloading(Track track) => _downloading.values.any(track.matches);

  Future<void> initialize() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
    final store = library.preferences;
    final choice = await store.getInt('play_mode');
    if (choice != null && choice >= 0 && choice < PlayMode.values.length) {
      mode = PlayMode.values[choice];
    }
    quality = await store.getInt('audio_quality') ?? quality;
    restoreQueue();
  }

  void restoreQueue() {
    _requestNumber++;
    _desiredPlaying = false;
    loading = false;
    error = null;
    actualQuality = 0;
    _recommendations = null;
    final data = library.data;
    final state = data.listening;
    _items = List.of(data.queue);
    // Older versions only saved history. Never guess from an older entry.
    final last = data.history.firstOrNull;
    final point =
        state.current ??
        (last == null
            ? null
            : ListenPoint(last.video, last.part, Duration.zero));
    final index = point?.findIn(_items) ?? -1;
    now = index < 0 ? null : _items[index];
    _source = now == null ? null : state.source;
    roaming = now != null && state.roaming;
    _pausedPosition = now == null
        ? Duration.zero
        : _safeOffset(now!, point!.position);
    _backStack
      ..clear()
      ..addAll(state.back);
    _forwardStack
      ..clear()
      ..addAll(state.forward);
    _shuffle.reset();
    if (state.current == null && now != null) {
      // Old versions did not store a source. Only infer it from one exact
      // queue match, never from a song shared between different playlists.
      bool same(List<Track> tracks) =>
          tracks.length == _items.length &&
          tracks.asMap().entries.every((e) => e.value.matches(_items[e.key]));
      final candidates = [
        if (same(data.favorites)) 'favorites',
        for (final list in data.playlists)
          if (same(list.tracks)) 'list:${list.id}',
      ];
      if (candidates.length == 1) {
        _source = candidates.single;
        _persist(library.update(listening: _snapshot(now!, Duration.zero)));
      }
    }
    _publishQueue();
    mediaItem.add(now == null ? null : _asMediaItem(now!));
    _publishPlayback();
    _publishWidget();
  }

  Duration _safeOffset(Track track, Duration value) {
    if (value.isNegative ||
        (track.seconds > 0 && value >= Duration(seconds: track.seconds))) {
      return Duration.zero;
    }
    return value;
  }

  ListeningState _snapshot(Track track, Duration offset) {
    final old = library.data.listening;
    final mark = ListenPoint(track.video, track.part, offset);
    final source = roaming ? null : _source;
    List<String> recent(List<String> stack) =>
        stack.skip((stack.length - 200).clamp(0, stack.length)).toList();
    return ListeningState(
      current: mark,
      source: source,
      roaming: roaming,
      lists: {...old.lists, ?source: mark},
      back: recent(_backStack),
      forward: recent(_forwardStack),
    );
  }

  Future<void> saveProgress() {
    final track = now;
    if (track == null || loading || _currentIndex < 0) return Future.value();
    final offset = _safeOffset(track, position);
    final saved = library.data.listening.current;
    if (saved == null ||
        saved.video != track.video ||
        saved.part != track.part) {
      return library.update(listening: _snapshot(track, offset));
    }
    if (saved.position == offset) return Future.value();
    return library.savePosition(offset);
  }

  void checkpoint() => _persist(saveProgress());

  @override
  Future<void> onTaskRemoved() async {
    await saveProgress();
    await library.flush();
  }

  Future<void> resumeList(List<Track> tracks, String source) async {
    final point = library.data.listening.lists[source];
    final index = point?.findIn(tracks) ?? -1;
    if (index < 0) return;
    if (!roaming &&
        _source == source &&
        now?.matches(tracks[index]) == true &&
        _items.length == tracks.length &&
        _items.asMap().entries.every((e) => e.value.matches(tracks[e.key]))) {
      if (!playing) await play();
      return;
    }
    await playList(
      tracks,
      start: index,
      source: source,
      offset: point!.position,
    );
  }

  Future<void> changeMode(PlayMode value) async {
    if (value == mode) return;
    mode = value;
    _shuffle.reset();
    _backStack.clear();
    _forwardStack.clear();
    _announce();
    _publishWidget();
    if (now != null) {
      _persist(library.update(listening: _snapshot(now!, position)));
    }
    await library.preferences.setInt('play_mode', value.index);
  }

  Future<void> changeQuality(int value) async {
    quality = value;
    _announce();
    await library.preferences.setInt('audio_quality', value);
  }

  void setRoaming(bool value) {
    _persist(saveProgress());
    roaming = value;
    if (value) _source = null;
    if (now != null) {
      _persist(library.update(listening: _snapshot(now!, position)));
    }
    if (value) {
      _prefetchRelated();
    } else {
      _recommendations = null;
    }
    _announce();
  }

  Future<void> startRoaming(Track seed) async {
    checkpoint();
    _source = null;
    roaming = true;
    if (mode == PlayMode.repeat) _persist(changeMode(PlayMode.sequence));
    await _replaceQueue([seed]);
  }

  Future<void> playList(
    List<Track> tracks, {
    int? start,
    String? source,
    Duration offset = Duration.zero,
  }) async {
    if (tracks.isEmpty) return;
    roaming = false;
    _source = source;
    await _replaceQueue(tracks, start: start, offset: offset);
  }

  Future<void> playFromList(
    List<Track> tracks,
    int index, {
    required bool details,
    String? source,
  }) async {
    final current = now;
    if (!details || current == null || !current.matches(tracks[index])) {
      if (source != null &&
          library.data.listening.lists[source]?.findIn(tracks) == index) {
        return resumeList(tracks, source);
      }
      return playList(tracks, start: index, source: source);
    }
    // Opening the current song changes the queue without seeking or resuming.
    roaming = false;
    _persist(saveProgress());
    _source = source;
    final queueTracks = List.of(tracks);
    queueTracks[index] = current;
    _resetQueue(queueTracks);
    _queueChanged();
  }

  void _resetQueue(List<Track> tracks) {
    _recommendations = null;
    _items = List.of(tracks);
    _backStack.clear();
    _forwardStack.clear();
    _shuffle.reset();
  }

  Future<void> _replaceQueue(
    List<Track> tracks, {
    int? start,
    Duration offset = Duration.zero,
  }) async {
    _persist(saveProgress());
    _resetQueue(tracks);
    _publishQueue();
    await _open(
      _items[start ?? (mode == PlayMode.shuffle ? _shuffleIndex(-1) : 0)],
      offset: offset,
      savePrevious: false,
    );
  }

  Future<void> playTrack(Track track) {
    _persist(saveProgress());
    _source = null;
    if (!_items.any((item) => item.key == track.key)) {
      _items = [..._items, track];
      _publishQueue();
    }
    _forwardStack.clear();
    return _open(track, rememberPrevious: true, savePrevious: false);
  }

  void enqueue(Track track, {bool next = false}) {
    if (now?.matches(track) == true) return;
    _items.removeWhere(track.matches);
    if (next) {
      _items.insert((_currentIndex + 1).clamp(0, _items.length), track);
    } else {
      _items.add(track);
    }
    _queueChanged();
  }

  Future<void> removeFromQueue(int index) async {
    if (index < 0 || index >= _items.length) return;
    if (index != _currentIndex) {
      _items.removeAt(index);
      _queueChanged();
      return;
    }
    final continuePlaying = playing;
    checkpoint();
    _items.removeAt(index);
    _publishQueue();
    if (_items.isNotEmpty && continuePlaying) {
      await _open(_items[index % _items.length], savePrevious: false);
      return;
    }
    // Do not make deleting the last item start another track.
    final next = _items.isEmpty ? null : _items[index % _items.length];
    final state = ListeningState(
      current: next == null
          ? null
          : ListenPoint(next.video, next.part, Duration.zero),
      lists: library.data.listening.lists,
      source: next == null ? null : _source,
      roaming: next != null && roaming,
    );
    final stopped = stop();
    final request = _requestNumber;
    _persist(library.update(queue: List.of(_items), listening: state));
    await stopped;
    if (request == _requestNumber) restoreQueue();
  }

  void moveQueueItem(int from, int to) {
    final moved = _items.removeAt(from);
    _items.insert(to, moved);
    _queueChanged();
  }

  int get _currentIndex {
    final track = now;
    return track == null
        ? -1
        : _items.indexWhere((item) => item.key == track.key);
  }

  int _shuffleIndex(int current) => _shuffle.choose(
    _items,
    current: current,
    counts: library.data.playCounts,
    lastPlayed: library.data.lastPlayed,
    sourceKey: library.sourceKey,
    now: DateTime.now(),
  );

  Future<void> _open(
    Track track, {
    bool rememberPrevious = false,
    Duration offset = Duration.zero,
    bool savePrevious = true,
  }) async {
    if (savePrevious) _persist(saveProgress());
    final previous = now;
    if (mode == PlayMode.shuffle &&
        rememberPrevious &&
        previous != null &&
        !previous.matches(track)) {
      _backStack.add(previous.key);
    }
    final request = ++_requestNumber;
    loading = true;
    error = null;
    _desiredPlaying = true;
    now = track;
    actualQuality = 0;
    _pausedPosition = _safeOffset(track, offset);
    _persist(
      library.update(
        queue: List.of(_items),
        listening: _snapshot(track, _pausedPosition),
      ),
    );
    _recommendations = null;
    _prefetchRelated();
    mediaItem.add(_asMediaItem(track));
    _announce();
    _publishWidget();
    try {
      await _audio.pause();
      if (request != _requestNumber) return;
      var cached = library.localFile(track);
      final resolved =
          cached?.track ?? (track.isLocal ? track : await api.resolve(track));
      if (request != _requestNumber) return;
      cached ??= library.localFile(resolved);
      final path = cached?.path;
      final audio = resolved.isLocal
          ? (Uri.parse(resolved.video), 0)
          : path != null
          ? (Uri.file(path), cached!.quality)
          : await api.audio(resolved, quality: quality);
      if (request != _requestNumber) return;
      final load = _sourceChanges.then((_) async {
        if (request != _requestNumber) return;
        await _audio
            .setAudioSource(
              AudioSource.uri(
                audio.$1,
                headers: path == null && !resolved.isLocal
                    ? api.audioHeaders
                    : null,
              ),
              initialPosition: _safeOffset(resolved, _pausedPosition),
            )
            .timeout(const Duration(seconds: 22));
        if (request != _requestNumber) return;
        _installedSource = request;
        now = resolved;
        actualQuality = audio.$2;
        final index = _items.indexWhere((item) => item.key == track.key);
        if (index >= 0) {
          if (resolved.key != track.key &&
              _items.any((item) => item.key == resolved.key)) {
            _items.removeAt(index);
          } else {
            _items[index] = resolved;
          }
          _publishQueue();
        }
        mediaItem.add(_asMediaItem(resolved));
        _persist(
          library.recordPlay(
            resolved,
            queue: List.of(_items),
            listening: _snapshot(
              resolved,
              _safeOffset(resolved, _pausedPosition),
            ),
          ),
        );
        if (_desiredPlaying) _beginAudio(request);
      });
      _sourceChanges = load.then<void>((_) {}, onError: (Object _) {});
      await load;
    } catch (failure) {
      if (request == _requestNumber) error = failure.toString();
    } finally {
      if (request == _requestNumber) {
        loading = false;
        _publishPlayback();
        _publishWidget();
      }
    }
  }

  void _beginAudio(int request) {
    unawaited(
      _audio.play().catchError((Object failure) {
        if (request != _requestNumber) return;
        error = failure.toString();
        _announce();
      }),
    );
  }

  @override
  Future<void> play() async {
    _desiredPlaying = true;
    if (loading) {
      _announce();
      _publishWidget();
      return;
    }
    if (now == null) {
      if (_items.isNotEmpty) await _open(_items.first);
    } else if (error != null || _requestNumber != _installedSource) {
      await _open(now!, offset: position, savePrevious: false);
    } else {
      _beginAudio(_requestNumber);
    }
  }

  @override
  Future<void> pause() async {
    _desiredPlaying = false;
    _announce();
    if (loading) _publishWidget();
    await _audio.pause();
    await saveProgress();
  }

  Future<void> toggle() => playing ? pause() : play();

  @override
  Future<dynamic> customAction(
    String name, [
    Map<String, dynamic>? extras,
  ]) async {
    if (name == 'cycle_mode') {
      await changeMode(
        PlayMode.values[(mode.index + 1) % PlayMode.values.length],
      );
      return null;
    }
    return super.customAction(name, extras);
  }

  @override
  Future<void> seek(Duration position) async {
    if (loading || now == null) return;
    if (_hasSource) {
      final request = _requestNumber;
      await _audio.seek(position);
      if (request != _requestNumber) return;
    } else {
      _pausedPosition = _safeOffset(now!, position);
      _publishPlayback();
    }
    await saveProgress();
  }

  bool _needsRelated({int remaining = 1}) {
    final seed = now;
    if (!roaming || seed == null || seed.isLocal || _items.isEmpty) {
      return false;
    }
    if (mode != PlayMode.shuffle) {
      return _items.length - 1 - _currentIndex <= remaining;
    }
    return _forwardStack.isEmpty &&
        _shuffle.remaining(_items, seed, library.sourceKey) <= remaining;
  }

  void _prefetchRelated() {
    if (_recommendations != null || !_needsRelated()) return;
    final seed = now!;
    late final Future<void> pending;
    pending = api
        .related(seed)
        .then<void>((related) {
          if (_recommendations != pending || !roaming) return;
          final seen = _items.map((item) => item.video).toSet();
          final fresh = related
              .where((item) => seen.add(item.video))
              .take(6)
              .toList();
          if (fresh.isEmpty) return;
          _items.addAll(fresh);
          _queueChanged();
        })
        .onError<Exception>((_, _) {
          // A failed prefetch must not interrupt the current audio.
        })
        .whenComplete(() {
          if (_recommendations == pending) _recommendations = null;
        });
    _recommendations = pending;
  }

  @override
  Future<void> skipToNext() => _advance(automatic: false);

  Future<void> _advance({required bool automatic}) async {
    if (_items.isEmpty) return;
    if (_needsRelated(remaining: 0)) {
      final request = _requestNumber;
      final wasPlaying = _desiredPlaying;
      _prefetchRelated();
      await _recommendations;
      if (!roaming) return;
      if (request != _requestNumber ||
          _items.isEmpty ||
          ((automatic || wasPlaying) && !_desiredPlaying)) {
        return;
      }
      if (roaming && _items.length == 1) {
        if (automatic) await pause();
        if (request != _requestNumber) return;
        error = '暂时没有新的漫游推荐，点下一首重试';
        _announce();
        return;
      }
    }
    if (mode == PlayMode.shuffle) {
      while (_forwardStack.isNotEmpty) {
        final key = _forwardStack.removeLast();
        final next = _items.indexWhere((track) => track.key == key);
        if (next >= 0) return _open(_items[next], rememberPrevious: true);
      }
      return _open(
        _items[_shuffleIndex(_currentIndex)],
        rememberPrevious: true,
      );
    }
    return _open(_items[(_currentIndex + 1) % _items.length]);
  }

  @override
  Future<void> skipToPrevious() async {
    if (_items.isEmpty) return;
    if (position > const Duration(seconds: 4) && !loading) {
      return seek(Duration.zero);
    }
    if (mode == PlayMode.shuffle) {
      while (_backStack.isNotEmpty) {
        final key = _backStack.removeLast();
        final previous = _items.indexWhere((track) => track.key == key);
        if (previous < 0) continue;
        if (now != null) _forwardStack.add(now!.key);
        return _open(_items[previous]);
      }
    }
    return _open(_items[(_currentIndex - 1) % _items.length]);
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    if (index >= 0 && index < _items.length) {
      await _open(_items[index], rememberPrevious: true);
    }
  }

  Future<void> _finished() async {
    if (_completing || !_desiredPlaying) return;
    _completing = true;
    final request = _requestNumber;
    try {
      if (mode == PlayMode.repeat && now != null) {
        await _audio.seek(Duration.zero);
        if (request == _requestNumber && _desiredPlaying) _beginAudio(request);
        return;
      }
      await _advance(automatic: true);
    } finally {
      _completing = false;
    }
  }

  void setSleepTimer(Duration? duration) {
    _sleepTimer?.cancel();
    sleepUntil = duration == null ? null : DateTime.now().add(duration);
    _sleepTimer = duration == null
        ? null
        : Timer(duration, () {
            sleepUntil = null;
            unawaited(pause());
          });
    _announce();
  }

  Future<void> download(Track track) async {
    if (track.isLocal) return;
    if (downloading(track)) return;
    _downloading[track.key] = track;
    _announce();
    File? temporary;
    final client = http.Client();
    try {
      final resolved = await api.resolve(track);
      final audio = await api.audio(resolved, quality: quality);
      final root = await getApplicationSupportDirectory();
      final folder = await Directory('${root.path}/audio')
          .create(recursive: true);
      final id = Uri.encodeComponent(resolved.key);
      final path =
          '${folder.path}/$id-${DateTime.now().microsecondsSinceEpoch}.m4a';
      temporary = File('$path.partial');
      final request = http.Request('GET', audio.$1)
        ..headers.addAll(api.audioHeaders);
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) throw const BiliException('缓存音频失败，请重试');
      await response.stream
          .timeout(const Duration(seconds: 30))
          .pipe(temporary.openWrite());
      final file = await temporary.rename(path);
      await library.storeFile(
        LocalAudio(
          resolved,
          path,
          audio.$2,
          await file.length(),
          isDefaultPart: track.part.isEmpty,
        ),
      );
    } finally {
      client.close();
      try {
        if (await temporary?.exists() == true) await temporary!.delete();
      } finally {
        _downloading.remove(track.key);
        _announce();
      }
    }
  }

  @override
  Future<void> stop() async {
    _pausedPosition = position;
    final save = saveProgress();
    _checkpointTimer?.cancel();
    _recommendations = null;
    _desiredPlaying = false;
    final stopping = ++_requestNumber;
    loading = false;
    await _audio.stop();
    if (stopping != _requestNumber) return save;
    _announce();
    _publishWidget();
    await super.stop();
    await save;
  }

  void _queueChanged() {
    final current = now;
    _persist(
      library.update(
        queue: List.of(_items),
        listening: current == null ? null : _snapshot(current, position),
      ),
    );
    _publishQueue();
    if (now == null) _publishWidget();
    _announce();
  }

  void _persist(Future<void> operation) {
    unawaited(
      operation.catchError((Object failure) {
        error = '本地保存失败：$failure';
        _announce();
      }),
    );
  }

  void _publishQueue() => queue.add(_items.map(_asMediaItem).toList());

  MediaItem _asMediaItem(Track track) => MediaItem(
    id: track.key,
    title: track.title,
    artist: track.author,
    artUri: track.cover.isEmpty ? null : Uri.tryParse(track.cover),
    duration: track.seconds > 0 ? Duration(seconds: track.seconds) : null,
  );

  void _announce() => changed.value++;

  void _publishPlayback() {
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {MediaAction.seek},
        androidCompactActionIndices: const [0, 1, 2],
        processingState: loading
            ? AudioProcessingState.loading
            : !_hasSource
            ? AudioProcessingState.idle
            : switch (_audio.processingState) {
                ProcessingState.idle => AudioProcessingState.idle,
                ProcessingState.loading => AudioProcessingState.loading,
                ProcessingState.buffering => AudioProcessingState.buffering,
                ProcessingState.ready => AudioProcessingState.ready,
                ProcessingState.completed => AudioProcessingState.completed,
              },
        playing: playing,
        updatePosition: position,
        bufferedPosition: _hasSource ? _audio.bufferedPosition : Duration.zero,
        queueIndex: _currentIndex >= 0 ? _currentIndex : null,
      ),
    );
    _announce();
  }

  bool get _widgetSpinning =>
      !loading &&
      _audio.playing &&
      _audio.processingState == ProcessingState.ready;

  void _publishWidget() {
    _lastWidgetSpinning = _widgetSpinning;
    unawaited(_sendWidget());
  }

  Future<void> _sendWidget() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await platform.invokeMethod<void>('widget', {
        'idle': now == null,
        'title': now?.title ?? '',
        'author': now?.author ?? '',
        'art': now?.cover ?? '',
        'playing': playing,
        'spinning': _lastWidgetSpinning,
        'mode': mode.label,
      });
    } on PlatformException {
      // Playback remains usable if the desktop widget cannot be updated.
    } on MissingPluginException {
      // The Flutter engine can start before an Android activity is attached.
    }
  }
}
