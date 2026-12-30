import 'dart:math';

import 'track.dart';

/// Samples without replacement inside each round, favoring tracks with fewer
/// plays and those that have not been heard recently.
class ShuffleCycle {
  ShuffleCycle({Random? random}) : _random = random ?? Random();
  final Random _random;
  final Set<String> _heard = {};

  void reset({Iterable<String> heard = const []}) {
    _heard
      ..clear()
      ..addAll(heard);
  }

  int remaining(
    List<Track> tracks,
    Track current,
    String Function(Track) sourceKey,
  ) {
    final currentKey = sourceKey(current);
    return tracks
        .map(sourceKey)
        .where((key) => key != currentKey && !_heard.contains(key))
        .toSet()
        .length;
  }

  int choose(
    List<Track> tracks, {
    int current = -1,
    required Map<String, int> counts,
    required Map<String, int> lastPlayed,
    required DateTime now,
    String Function(Track)? sourceKey,
  }) {
    String identity(Track track) => sourceKey?.call(track) ?? track.key;
    if (tracks.isEmpty) return -1;
    final hasCurrent = current >= 0 && current < tracks.length;
    final currentKey = hasCurrent ? identity(tracks[current]) : null;
    if (currentKey != null) _heard.add(currentKey);
    final byKey = <String, int>{};
    for (final (index, track) in tracks.indexed) {
      final key = identity(track);
      if (track.key == key || !byKey.containsKey(key)) byKey[key] = index;
    }
    var candidates = byKey.values
        .where((i) => !_heard.contains(identity(tracks[i])))
        .toList();
    if (candidates.isEmpty) {
      _heard.clear();
      candidates = byKey.values
          .where((i) => identity(tracks[i]) != currentKey)
          .toList();
      if (candidates.isEmpty) {
        _heard.add(currentKey!);
        return current;
      }
    }
    final weights = candidates.map((index) {
      final key = tracks[index].key;
      final timestamp = lastPlayed[key];
      final hours = timestamp == null
          ? 168
          : ((now.millisecondsSinceEpoch - timestamp) ~/ 3600000).clamp(0, 168);
      return (0.35 + 0.65 * hours / 168) / (1 + max(0, counts[key] ?? 0));
    }).toList();
    var roll = _random.nextDouble() * weights.fold<double>(0, (a, b) => a + b);
    for (final (position, weight) in weights.indexed) {
      roll -= weight;
      if (roll <= 0) {
        final index = candidates[position];
        _heard.add(identity(tracks[index]));
        return index;
      }
    }
    final last = candidates.last;
    _heard.add(identity(tracks[last]));
    return last;
  }
}
