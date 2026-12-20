import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'track.dart';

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
  });

  factory LibraryData.decode(String input) {
    final map = object(jsonDecode(input));
    if (map['format'] == 'android-music-library') {
      if (map['version'] != 1) throw const FormatException('备份版本不受支持');
      return LibraryData(
        favorites: _tracks(map['favorites']),
        history: _tracks(map['history']),
        queue: _tracks(map['queue']),
        playlists: [
          for (final row in array(map['playlists']).map(object))
            if (string(row['id']).isNotEmpty && string(row['name']).isNotEmpty)
              NamedPlaylist(
                string(row['id']),
                string(row['name']),
                _tracks(row['tracks']),
              ),
        ],
        playCounts: _counters(map['playCounts']),
        lastPlayed: _counters(map['lastPlayed']),
        alternateSources: object(map['alternateSources']).map(
          (key, value) => MapEntry(key, string(value)),
        )..removeWhere((key, value) => value.isEmpty || key == value),
      );
    }
    if (![
      'favorites',
      'play_history',
      'current_queue',
      'user_playlists_enhanced',
    ].any(map.containsKey)) {
      throw const FormatException('无法识别此音乐备份');
    }
    final playlists = <NamedPlaylist>[];
    final entries = array(_unpack(map['user_playlists_enhanced'])).map(object);
    for (final info in entries) {
      final id = string(info['id']);
      final name = string(info['name']);
      if (name.isEmpty || id.isEmpty) continue;
      playlists.add(
        NamedPlaylist(id, name, _tracks(_unpack(map['playlist_songs_$id']))),
      );
    }
    return LibraryData(
      favorites: _tracks(_unpack(map['favorites'])),
      history: _tracks(_unpack(map['play_history'])),
      queue: _tracks(_unpack(map['current_queue'])),
      playlists: playlists,
    );
  }

  final List<Track> favorites;
  final List<Track> history;
  final List<Track> queue;
  final List<NamedPlaylist> playlists;
  final Map<String, int> playCounts;
  final Map<String, int> lastPlayed;
  final Map<String, String> alternateSources;

  String encode() => jsonEncode({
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
  static List<Track> _tracks(Object? value) =>
      array(value)
          .map((row) => Track.fromJson(object(row)))
          .where((track) => track.video.isNotEmpty && track.title.isNotEmpty)
          .toList();
  static Map<String, int> _counters(Object? value) =>
      object(value).map((key, count) => MapEntry(key, number(count)));
}

class MusicLibrary extends ChangeNotifier {
  MusicLibrary(this.preferences);
  final SharedPreferencesAsync preferences;
  static const _dataKey = 'music_library_v1';
  static const _cacheKey = 'music_cache_v1';

  LibraryData _data = const LibraryData();
  LibraryData get data => _data;
  List<LocalAudio> _cached = const [];
  List<LocalAudio> get cached => List.unmodifiable(_cached);
  Future<void> _pending = Future<void>.value();
  String? loadError;

  Future<void> initialize() async {
    final saved = await preferences.getString(_dataKey);
    final cache = await preferences.getString(_cacheKey);
    try {
      if (saved != null) _data = LibraryData.decode(saved);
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
  }) {
    _data = LibraryData(
      favorites: favorites ?? _data.favorites,
      history: history ?? _data.history,
      queue: queue ?? _data.queue,
      playlists: playlists ?? _data.playlists,
      playCounts: playCounts ?? _data.playCounts,
      lastPlayed: lastPlayed ?? _data.lastPlayed,
      alternateSources: alternateSources ?? _data.alternateSources,
    );
    final encoded = _data.encode();
    final saved = _write(() => preferences.setString(_dataKey, encoded));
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

  Future<void> recordPlay(Track track, {List<Track>? queue}) => update(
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

  Future<void> import(LibraryData backup) => update(
    favorites: backup.favorites,
    history: backup.history,
    queue: backup.queue,
    playlists: backup.playlists,
    playCounts: backup.playCounts,
    lastPlayed: backup.lastPlayed,
    alternateSources: backup.alternateSources,
  );
}
