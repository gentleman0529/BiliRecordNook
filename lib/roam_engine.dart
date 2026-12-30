import 'dart:math';

import 'music_library.dart';
import 'roam_preferences.dart';
import 'track.dart';

/// Only text and local listening signals are used. No audio analysis.
class RoamEngine {
  RoamEngine(this.library, {Random? random}) : _random = random ?? Random();
  final MusicLibrary library;
  final Random _random;

  List<Track> anchors(Track seed) {
    final data = library.data;
    final seen = {seed.video};
    final authors = {seed.author};
    final result = [if (!seed.isLocal && !library.roam.hidden(seed)) seed];
    final reserve = <Track>[];
    final candidates = data.favorites
        .take(60)
        .followedBy(data.history.take(40))
        .followedBy(data.playlists.expand((p) => p.tracks.take(4)).take(40));
    for (final track in candidates) {
      if (track.isLocal ||
          library.roam.hidden(track) ||
          library.roam.skipped(track) ||
          !seen.add(track.video)) {
        continue;
      }
      if (track.author.isEmpty || authors.add(track.author)) {
        result.add(track);
      } else {
        reserve.add(track);
      }
      if (result.length == 3) break;
    }
    return [...result, ...reserve.take(3 - result.length)];
  }

  // Keep one reference to the original taste as the queue drifts. Each batch
  // uses a different companion and keeps one unused anchor for retries.
  int _turn = 0;
  List<Track> sources(Track current, List<Track> anchors) {
    final used = <String>{};
    bool eligible(Track track) =>
        !track.isLocal &&
        !library.roam.hidden(track) &&
        !library.roam.skipped(track) &&
        used.add(track.video);
    final first = eligible(current);
    final rest = anchors.where(eligible).toList();
    final keepOrigin =
        library.roam.style == RoamStyle.similar &&
        rest.isNotEmpty &&
        rest.first.video == anchors.first.video;
    if (rest.isNotEmpty && !keepOrigin) {
      final index = _turn++ % rest.length;
      rest.insert(0, rest.removeAt(index));
    }
    return [if (first) current, ...rest];
  }

  static final _words = RegExp(
    r'[a-z0-9]+|[\u3400-\u9fff\u3040-\u30ff\uac00-\ud7af]+',
  );
  static const _noise = {
    'mv',
    'music',
    'live',
    'official',
    'video',
    'audio',
    'hd',
    '4k',
    '完整版',
    '纯享版',
  };
  static Set<String> _tokens(String title) {
    final result = <String>{};
    for (final match in _words.allMatches(title.toLowerCase())) {
      final word = match[0]!;
      if (_noise.contains(word)) continue;
      if (word.codeUnitAt(0) < 128 || word.length <= 2) {
        if (word.length > 1) result.add(word);
      } else {
        for (var i = 0; i < word.length - 1; i++) {
          result.add(word.substring(i, i + 2));
        }
      }
    }
    return result;
  }

  // Check availability as soon as the first response arrives. Build the
  // taste profile and score only once, after combining the responses.
  Iterable<Track> eligible(
    List<Track> candidates,
    List<Track> queue,
    Set<String> excluded,
  ) sync* {
    final data = library.data;
    final prefs = library.roam;
    final seen = {
      ...excluded,
      for (final t in [...queue, ...data.history.take(100)]) t.video,
    };
    final titles = {
      for (final t in queue.followedBy(data.history.take(100)))
        if (t.author.isNotEmpty) (t.author, t.title.trim().toLowerCase()),
    };
    for (final t in candidates) {
      if (t.isLocal ||
          t.title.trim().isEmpty ||
          prefs.hidden(t) ||
          prefs.skipped(t) ||
          !seen.add(t.video)) {
        continue;
      }
      if (t.author.isNotEmpty &&
          !titles.add((t.author, t.title.trim().toLowerCase()))) {
        continue;
      }
      yield t;
    }
  }

  List<Track> rank({
    required List<Track> candidates,
    required List<Track> references,
    required List<Track> queue,
    required Track current,
    Set<String> excluded = const {},
    int limit = 6,
  }) {
    final data = library.data;
    final prefs = library.roam;
    final choices = eligible(candidates, queue, excluded).toList();
    if (choices.isEmpty) return const [];
    final authors = <String, double>{};
    final terms = <String, double>{};
    void sample(Track track, double weight) {
      if (prefs.hidden(track) || prefs.skipped(track)) return;
      if (track.author.isNotEmpty) {
        authors.update(track.author, (w) => w + weight, ifAbsent: () => weight);
      }
      for (final t in _tokens(track.title)) {
        terms.update(t, (w) => w + weight, ifAbsent: () => weight);
      }
    }

    for (final (i, t) in data.history.take(80).indexed) {
      final plays = data.playCounts[t.key] ?? 1;
      sample(t, (1 + min(plays, 5) * 0.12) / (1 + i * 0.09));
    }
    for (final t in data.favorites.take(160)) {
      sample(t, 2);
    }
    for (final list in data.playlists.take(32)) {
      for (final word in _tokens(list.name)) {
        terms[word] = (terms[word] ?? 0) + 2;
      }
      for (final t in list.tracks.take(4)) {
        sample(t, 0.4);
      }
    }
    // In similar mode unrelated favorites may broaden the candidate pool,
    // but only the starting song defines what counts as similar.
    final focus = prefs.style == RoamStyle.similar
        ? references.take(1)
        : references;
    final refs = [for (final t in focus) (t, _tokens(t.title))];
    final scored = <({Track track, double score})>[];
    for (final t in choices) {
      final words = _tokens(t.title);
      double similarity = 0;
      for (final (ref, tokens) in refs) {
        final overlap =
            words.where(tokens.contains).length /
            sqrt(max(1, words.length * tokens.length));
        final author = t.author.isNotEmpty && ref.author == t.author;
        similarity = max(similarity, 0.75 * overlap + (author ? 0.25 : 0));
      }
      final text =
          words.fold<double>(0, (sum, w) => sum + min(1, (terms[w] ?? 0) / 3)) /
          sqrt(max(1, words.length));
      final taste =
          0.60 * min(1.0, text) + 0.40 * min(1.0, (authors[t.author] ?? 0) / 4);
      final score = switch (prefs.style) {
        RoamStyle.similar => 0.7 * similarity + 0.3 * taste,
        RoamStyle.balanced =>
          0.5 * similarity + 0.45 * taste + 0.05 * _random.nextDouble(),
        RoamStyle.explore => 0.7 * (1 - similarity) + 0.3 * taste,
      };
      scored.add((
        track: t,
        score: score - 0.17 * min(3, prefs.authorSkips(t.author)),
      ));
    }
    scored.sort((a, b) => b.score.compareTo(a.score));
    final output = <Track>[];
    final counts = <String, int>{};
    var last = queue.isEmpty ? current.author : queue.last.author;
    while (scored.isNotEmpty && output.length < limit) {
      final index = scored.indexWhere(
        (s) =>
            s.track.author.isEmpty ||
            (last != s.track.author && (counts[s.track.author] ?? 0) < 2),
      );
      if (index < 0 && output.isNotEmpty) break;
      final chosen = scored.removeAt(max(0, index)).track;
      output.add(chosen);
      last = chosen.author;
      counts[last] = (counts[last] ?? 0) + 1;
    }
    return output;
  }
}
