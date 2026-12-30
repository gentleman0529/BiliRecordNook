import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'track.dart';
import 'roam_preferences.dart';
import 'listening_state.dart';

class NamedPlaylist {
  const NamedPlaylist(this.id, this.name, this.tracks);
  final String id;
  final String name;
  final List<Track> tracks;

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'tracks': tracks};
}

class LocalAudio {
  const LocalAudio(
    this.track,
    this.path,
    this.quality,
    this.bytes, {
    this.isDefaultPart = false,
  });
  factory LocalAudio.fromJson(Map<String, Object?> json) => LocalAudio(
    Track.fromJson(object(json['track'])),
    string(json['path']),
    number(json['quality']),
    number(json['bytes']),
    isDefaultPart: json['isDefaultPart'] == true,
  );

  final Track track;
  final String path;
  final int quality;
  final int bytes;
  final bool isDefaultPart;
  bool get isLocal => path.startsWith('content://');
  String? get availablePath => isLocal || File(path).existsSync() ? path : null;
  Map<String, Object?> toJson() => {
    'track': track,
    'path': path,
    'quality': quality,
    'bytes': bytes,
    if (isDefaultPart) 'isDefaultPart': true,
  };
}

class LibraryData {
  const LibraryData({
    this.favorites = const [],
    this.history = const [],
    this.queue = const [],
    this.playlists = const [],
    this.playCounts = const {},
    this.lastPlayed = const {},
    this.alternateSources = const {},
    this.listening = const ListeningState(),
    this.canReplace = true,
  });

  factory LibraryData.decode(String input) =>
      LibraryData._fromJson(jsonDecode(input));

  factory LibraryData._fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('请选择音乐库 JSON 文件');
    }
    final map = raw;
    final native = map['format'] == 'android-music-library';
    if (map.containsKey('format') && !native ||
        map.containsKey('backup_format') &&
            map['backup_format'] != 'bilimusic') {
      throw const FormatException('无法识别此音乐备份');
    }
    if (native && map['version'] != 1 ||
        !native &&
            map.containsKey('backup_version') &&
            !const [1, 2].contains(map['backup_version'])) {
      throw const FormatException('备份版本不受支持');
    }
    final historyKey = native ? 'history' : 'play_history';
    final queueKey = native ? 'queue' : 'current_queue';
    final playlistKey = native ? 'playlists' : 'user_playlists_enhanced';
    final sections = ['favorites', historyKey, queueKey, playlistKey];
    final complete = sections.every(map.containsKey);
    if ((native && !complete) ||
        (!native &&
            !map.containsKey('favorites') &&
            !map.containsKey(historyKey) &&
            !map.containsKey(playlistKey))) {
      throw const FormatException('无法识别此音乐备份或缺少必要列表');
    }
    List<Object?> rows(String key) {
      if (!map.containsKey(key)) return const [];
      final value = native ? map[key] : _unpack(map[key]);
      if (value is! List) throw FormatException('备份中的 $key 列表损坏');
      return value;
    }

    final playlists = <NamedPlaylist>[];
    final ids = <String>{};
    for (final row in rows(playlistKey)) {
      final entry = object(row);
      final id = entry['id'];
      final name = entry['name'];
      if (id is! String ||
          id.trim().isEmpty ||
          !ids.add(id) ||
          name is! String ||
          name.trim().isEmpty) {
        throw const FormatException('歌单信息不完整或编号重复');
      }
      final field = 'playlist_songs_$id';
      if (!native && !map.containsKey(field)) {
        throw FormatException('缺少「$name」的歌曲列表');
      }
      final tracks = _tracks(native ? entry['tracks'] : rows(field));
      if (!native &&
          entry.containsKey('songCount') &&
          entry['songCount'] != tracks.length) {
        throw FormatException('「$name」的曲目数量与备份不符');
      }
      playlists.add(NamedPlaylist(id, name, tracks));
    }
    if (!native &&
        map.keys
            .where((k) => k.startsWith('playlist_songs_'))
            .any((k) => !ids.contains(k.substring('playlist_songs_'.length)))) {
      throw const FormatException('备份中有缺少歌单信息的曲目列表');
    }
    if (!native && map.containsKey('user_playlists')) {
      final index = rows('user_playlists');
      if (index.length != ids.length ||
          index.toSet().length != ids.length ||
          !ids.containsAll(index)) {
        throw const FormatException('歌单目录与备份内容不一致');
      }
    }
    if (native &&
        map.containsKey('alternateSources') &&
        map['alternateSources'] is! Map) {
      throw const FormatException('同音源记录损坏');
    }
    return LibraryData(
      favorites: _tracks(rows('favorites')),
      history: _tracks(rows(historyKey)),
      queue: _tracks(rows(queueKey)),
      playlists: playlists,
      canReplace: complete,
      listening: native
          ? ListeningState.fromJson(map['listening'])
          : const ListeningState(),
      playCounts: native ? _counters(map['playCounts']) : const {},
      lastPlayed: native ? _counters(map['lastPlayed']) : const {},
      alternateSources: native
          ? object(map['alternateSources']).map((k, v) {
              if (v is! String || v.isEmpty || v == k) {
                throw const FormatException('同音源记录无效');
              }
              return MapEntry(k, v);
            })
          : const {},
    );
  }

  final bool canReplace;
  final ListeningState listening;

  LibraryData withListening(ListeningState state) => LibraryData(
    favorites: favorites,
    history: history,
    queue: queue,
    playlists: playlists,
    playCounts: playCounts,
    lastPlayed: lastPlayed,
    alternateSources: alternateSources,
    listening: state,
    canReplace: canReplace,
  );

  LibraryData merge(LibraryData incoming) {
    List<Track> append(List<Track> old, List<Track> extra) {
      final seen = old.map((t) => t.key).toSet();
      return [...old, ...extra.where((t) => seen.add(t.key))];
    }

    final byId = {for (final list in playlists) list.id: list};
    for (final list in incoming.playlists) {
      final old = byId[list.id];
      byId[list.id] = NamedPlaylist(
        list.id,
        old?.name ?? list.name,
        append(old?.tracks ?? const [], list.tracks),
      );
    }
    Map<String, int> maxima(Map<String, int> local, Map<String, int> extra) {
      final result = Map.of(local);
      for (final entry in extra.entries) {
        if ((result[entry.key] ?? -1) < entry.value) {
          result[entry.key] = entry.value;
        }
      }
      return result;
    }

    return LibraryData(
      favorites: append(favorites, incoming.favorites),
      history: append(history, incoming.history).take(200).toList(),
      playlists: byId.values.toList(),
      queue: queue,
      listening: listening,
      playCounts: maxima(playCounts, incoming.playCounts),
      lastPlayed: maxima(lastPlayed, incoming.lastPlayed),
      alternateSources: {...incoming.alternateSources, ...alternateSources},
    );
  }

  final List<Track> favorites;
  final List<Track> history;
  final List<Track> queue;
  final List<NamedPlaylist> playlists;
  final Map<String, int> playCounts;
  final Map<String, int> lastPlayed;
  final Map<String, String> alternateSources;

  String encode({int? generation}) => jsonEncode({
    'generation': ?generation,
    'listening': listening,
    'format': 'android-music-library',
    'version': 1,
    'favorites': favorites,
    'history': history,
    'queue': queue,
    'playlists': playlists,
    'playCounts': playCounts,
    'lastPlayed': lastPlayed,
    'alternateSources': alternateSources,
  });

  static Object? _unpack(Object? raw) => raw is String ? jsonDecode(raw) : raw;
  static List<Track> _tracks(Object? value) {
    if (value is! List) throw const FormatException('歌曲列表缺失或损坏');
    return value.map((row) {
      final data = object(row);
      final video = data['video'] ?? data['id'];
      final part = data['part'] ?? data['cid'];
      final page = data['currentPageIndex'];
      final pages = data['pages'];
      if ((part != null && part is! String && part is! int) ||
          (page != null &&
              (page is! int ||
                  page < 0 ||
                  (pages is List &&
                      pages.isNotEmpty &&
                      page >= pages.length)))) {
        throw const FormatException('歌曲分 P 信息损坏');
      }
      if (video is! String ||
          video.trim().isEmpty ||
          data['title'] is! String ||
          (data['title'] as String).trim().isEmpty) {
        throw const FormatException('存在缺少编号、标题或分 P 错误的歌曲');
      }
      return Track.fromJson(data);
    }).toList();
  }

  static Map<String, int> _counters(Object? value) {
    if (value == null) return const {};
    if (value is! Map) throw const FormatException('播放统计损坏');
    return object(value).map((key, v) {
      if (v is! int || v < 0) throw const FormatException('播放统计无效');
      return MapEntry(key, v);
    });
  }
}

class MusicLibrary extends ChangeNotifier {
  MusicLibrary(this.preferences);
  final SharedPreferencesAsync preferences;
  late final roam = RoamPreferences(preferences);
  static const _dataKey = 'music_library_v1';
  static const _positionKey = 'music_position_v1';
  int _generation = 0;
  bool _importing = false;
  static const _cacheKey = 'music_cache_v1';

  LibraryData _data = const LibraryData();
  LibraryData get data => _data;
  List<LocalAudio> _cached = const [];
  List<LocalAudio> get cached => List.unmodifiable(_cached);
  Future<void> _pending = Future<void>.value();
  String? loadError;

  Future<void> initialize() async {
    await roam.load();
    final saved = await preferences.getString(_dataKey);
    final cache = await preferences.getString(_cacheKey);
    try {
      if (saved != null) {
        final raw = jsonDecode(saved);
        _data = LibraryData._fromJson(raw);
        _generation = number(object(raw)['generation']);
        final checkpoint = await preferences.getString(_positionKey);
        if (checkpoint != null) {
          try {
            final point = object(jsonDecode(checkpoint));
            final ms = point['ms'];
            if (point['generation'] == _generation &&
                ms is int &&
                ms >= 0 &&
                ms <= 2147483647) {
              _data = _data.withListening(
                _data.listening.at(Duration(milliseconds: ms)),
              );
            }
          } on FormatException {
            /* Fall back to the full library snapshot. */
          }
        }
      }
      if (cache != null) {
        _cached = array(jsonDecode(cache))
            .map((row) => LocalAudio.fromJson(object(row)))
            .where((row) => row.availablePath != null)
            .toList();
      }
    } on FormatException catch (error) {
      loadError = error.message;
    }
  }

  Future<void> flush() => _pending;

  Future<void> _write(Future<void> Function() task) {
    final next = _pending.then((_) => task());
    _pending = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<void> update({
    List<Track>? favorites,
    List<Track>? history,
    List<Track>? queue,
    List<NamedPlaylist>? playlists,
    Map<String, int>? playCounts,
    Map<String, int>? lastPlayed,
    Map<String, String>? alternateSources,
    ListeningState? listening,
  }) {
    if (_importing) {
      // Playback may advance while a merge is being committed. Apply queue
      // updates to the committed library instead of dropping the new track.
      if (favorites == null &&
          history == null &&
          playlists == null &&
          playCounts == null &&
          lastPlayed == null &&
          alternateSources == null) {
        return _pending.then((_) => update(queue: queue, listening: listening));
      }
      return Future.error(StateError('正在导入曲库，请稍后重试'));
    }
    if (listening != null) _generation++;
    _data = LibraryData(
      favorites: favorites ?? _data.favorites,
      history: history ?? _data.history,
      queue: queue ?? _data.queue,
      playlists: playlists ?? _data.playlists,
      playCounts: playCounts ?? _data.playCounts,
      lastPlayed: lastPlayed ?? _data.lastPlayed,
      alternateSources: alternateSources ?? _data.alternateSources,
      listening: listening ?? _data.listening,
    );
    final encoded = _data.encode(generation: _generation);
    final saved = _write(() => preferences.setString(_dataKey, encoded));
    notifyListeners();
    return saved;
  }

  // Periodic updates write a tiny checkpoint. A new selection or replacement
  // advances the generation so an old checkpoint cannot seek a different song.
  Future<void> savePosition(Duration position) {
    if (_importing) {
      final track = _data.listening.current;
      return _pending.then((_) async {
        if (identical(track, _data.listening.current)) {
          await savePosition(position);
        }
      });
    }
    if (_data.listening.current == null) return Future.value();
    _data = _data.withListening(_data.listening.at(position));
    final value = jsonEncode({
      'generation': _generation,
      'ms': position.inMilliseconds,
    });
    final saved = _write(() => preferences.setString(_positionKey, value));
    notifyListeners();
    return saved;
  }

  bool isFavorite(Track track) => _data.favorites.any(track.matches);

  String sourceKey(Track track) =>
      _data.alternateSources[track.key] ?? track.key;

  Future<void> linkSources(Track preferred, Track alternate) {
    final links = Map.of(_data.alternateSources);
    links.removeWhere(
      (key, value) =>
          key == alternate.key ||
          value == alternate.key ||
          key == preferred.key ||
          value == preferred.key,
    );
    links[alternate.key] = preferred.key;
    return update(alternateSources: links);
  }

  Future<void> unlinkSource(Track track) => update(
    alternateSources: Map.of(_data.alternateSources)
      ..removeWhere((key, value) => key == track.key || value == track.key),
  );

  Future<void> toggleFavorite(Track track) {
    if (isFavorite(track)) {
      return update(
        favorites: _data.favorites
            .where((item) => !track.matches(item))
            .toList(),
      );
    }
    return update(favorites: [track, ..._data.favorites]);
  }

  Future<void> recordPlay(
    Track track, {
    List<Track>? queue,
    ListeningState? listening,
  }) {
    if (_importing) {
      return _pending.then(
        (_) => recordPlay(track, queue: queue, listening: listening),
      );
    }
    return update(
      listening: listening,
      queue: queue,
      history: [
        track,
        ..._data.history.where((entry) => !track.matches(entry)).take(199),
      ],
      playCounts: {
        ..._data.playCounts,
        track.key: (_data.playCounts[track.key] ?? 0) + 1,
      },
      lastPlayed: {
        ..._data.lastPlayed,
        track.key: DateTime.now().millisecondsSinceEpoch,
      },
    );
  }

  Future<void> addPlaylist(String name, {List<Track> tracks = const []}) =>
      update(
        playlists: [
          NamedPlaylist(
            DateTime.now().microsecondsSinceEpoch.toString(),
            name,
            tracks,
          ),
          ..._data.playlists,
        ],
      );

  Future<int> fileTracks(
    List<Track> tracks, {
    required String? targetId,
    String? sourceId,
    bool move = false,
  }) async {
    final playlists = _data.playlists;
    final target = playlists.where((item) => item.id == targetId).firstOrNull;
    if (targetId != null && target == null) return 0;
    final destination = target?.tracks ?? _data.favorites;
    var requested = tracks;
    List<Track>? remaining;
    if (move) {
      if (sourceId == targetId) return 0;
      final source = sourceId == null
          ? _data.favorites
          : playlists.where((item) => item.id == sourceId).firstOrNull?.tracks;
      if (source == null) return 0;
      final keys = tracks.map((track) => track.key).toSet();
      requested = source.where((track) => keys.contains(track.key)).toList();
      if (requested.isEmpty) return 0;
      remaining = source.where((track) => !keys.contains(track.key)).toList();
    }
    final additions = <Track>[];
    for (final track in requested) {
      bool duplicate(Track existing) =>
          move ? existing.key == track.key : track.matches(existing);
      if (!destination.any(duplicate) && !additions.any(duplicate)) {
        additions.add(track);
      }
    }
    if (additions.isEmpty && !move) return 0;
    final combined = [...additions, ...destination];
    await update(
      favorites: targetId == null
          ? combined
          : (sourceId == null ? remaining : null),
      playlists: [
        for (final item in playlists)
          if (item.id == targetId)
            NamedPlaylist(item.id, item.name, combined)
          else if (move && item.id == sourceId)
            NamedPlaylist(item.id, item.name, remaining!)
          else
            item,
      ],
    );
    return move ? requested.length : additions.length;
  }

  Future<int> mergeRemotePlaylist(
    String id,
    String title,
    List<Track> tracks,
  ) async {
    final existing = _data.playlists.where((item) => item.id == id).firstOrNull;
    final seen =
        existing?.tracks.map((track) => track.video).toSet() ?? <String>{};
    final added = tracks.where((track) => seen.add(track.video)).toList();
    if (existing == null) {
      await update(
        playlists: [NamedPlaylist(id, title, added), ..._data.playlists],
      );
    } else if (added.isNotEmpty) {
      await savePlaylist(
        NamedPlaylist(id, existing.name, [...existing.tracks, ...added]),
      );
    }
    return added.length;
  }

  Future<void> savePlaylist(NamedPlaylist value) => update(
    playlists: [
      for (final item in _data.playlists) item.id == value.id ? value : item,
    ],
  );

  Future<void> removePlaylist(String id) => update(
    playlists: _data.playlists.where((item) => item.id != id).toList(),
  );

  LocalAudio? localFile(Track track) {
    for (final file in _cached) {
      final matchesDefault =
          track.part.isEmpty &&
          file.isDefaultPart &&
          file.track.video == track.video;
      if ((track.key == file.track.key || matchesDefault) &&
          file.availablePath != null) {
        return file;
      }
    }
    return null;
  }

  Future<void> storeFile(LocalAudio file) async {
    final previous = _cached
        .where((item) => item.track.key == file.track.key)
        .firstOrNull;
    final entry = previous?.isDefaultPart == true && !file.isDefaultPart
        ? LocalAudio(
            file.track,
            file.path,
            file.quality,
            file.bytes,
            isDefaultPart: true,
          )
        : file;
    await _saveCache([
      entry,
      ..._cached.where((item) => item.track.key != file.track.key),
    ]);
    if (previous != null &&
        previous.path != file.path &&
        !previous.isLocal &&
        previous.availablePath != null) {
      await File(previous.path).delete();
    }
  }

  Future<int> addScannedAudio(List<LocalAudio> found) async {
    final known = _cached.map((item) => item.path).toSet();
    final added = found.where((item) => known.add(item.path)).toList();
    if (added.isNotEmpty) await _saveCache([...added, ..._cached]);
    return added.length;
  }

  Future<void> reorderCache(List<Track> ordered) async {
    final byKey = {for (final item in _cached) item.track.key: item};
    final reordered = <LocalAudio>[];
    for (final track in ordered) {
      if (byKey.remove(track.key) case final item?) reordered.add(item);
    }
    await _saveCache([...byKey.values, ...reordered]);
  }

  Future<void> removeFile(LocalAudio file) =>
      removeCachedTracks({file.track.key});

  Future<void> removeCachedTracks(Set<String> keys) async {
    final candidates = _cached
        .where((item) => keys.contains(item.track.key))
        .toList();
    final removed = <LocalAudio>{};
    FileSystemException? failure;
    for (final item in candidates) {
      try {
        if (!item.isLocal && item.availablePath != null) {
          await File(item.path).delete();
        }
      } on FileSystemException catch (error) {
        if (item.availablePath != null) {
          failure ??= error;
          continue;
        }
      }
      removed.add(item);
    }
    if (removed.isNotEmpty) {
      await _saveCache(
        _cached.where((item) => !removed.contains(item)).toList(),
      );
    }
    if (failure != null) throw failure;
  }

  Future<void> _saveCache(List<LocalAudio> files) {
    _cached = files;
    final encoded = jsonEncode(files);
    final saved = _write(() => preferences.setString(_cacheKey, encoded));
    notifyListeners();
    return saved;
  }

  Future<void> import(LibraryData backup, {bool merge = false}) async {
    if (_importing) throw StateError('已有导入正在进行');
    if (!merge && !backup.canReplace) throw const FormatException('备份不完整，只能合并');
    _importing = true;
    try {
      final next = merge ? _data.merge(backup) : backup;
      final revision = _generation + 1;
      final value = next.encode(generation: revision);
      // One DataStore key contains the entire library. Publish only after commit.
      await _write(() => preferences.setString(_dataKey, value));
      _data = next;
      _generation = revision;
      loadError = null;
    } finally {
      _importing = false;
    }
    notifyListeners();
  }
}
