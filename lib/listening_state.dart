import 'track.dart';

/// Persist identities, never row numbers: playlists can be reordered or synced.
class ListenPoint {
  const ListenPoint(this.video, this.part, this.position);
  final String video;
  final String part;
  final Duration position;

  factory ListenPoint.fromJson(Object? raw) {
    final data = object(raw);
    final video = data['video'];
    final part = data['part'];
    final ms = data['ms'];
    if (video is! String ||
        video.trim().isEmpty ||
        part is! String ||
        ms is! int ||
        ms < 0 ||
        ms > 2147483647) {
      throw const FormatException('续播记录损坏');
    }
    return ListenPoint(video, part, Duration(milliseconds: ms));
  }

  Map<String, Object> toJson() => {
    'video': video,
    'part': part,
    'ms': position.inMilliseconds,
  };

  int findIn(List<Track> tracks) {
    final exact = tracks.indexWhere((t) => t.video == video && t.part == part);
    if (exact >= 0) return exact;
    // Unresolved Bilibili submissions point to their default part.
    return tracks.indexWhere((t) => t.video == video && t.part.isEmpty);
  }
}

class ListeningState {
  const ListeningState({
    this.current,
    this.source,
    this.roaming = false,
    this.anchors = const [],
    this.suggested = const {},
    this.lists = const {},
    this.back = const [],
    this.forward = const [],
  });

  final ListenPoint? current;
  final String? source;
  final bool roaming;
  final List<Track> anchors;
  final Set<String> suggested;
  final Map<String, ListenPoint> lists;
  final List<String> back;
  final List<String> forward;

  factory ListeningState.fromJson(Object? raw) {
    if (raw == null) return const ListeningState();
    final data = object(raw);
    if (raw is! Map ||
        data['lists'] is! Map ||
        (data['source'] != null && data['source'] is! String)) {
      throw const FormatException('续播信息损坏');
    }
    List<String> stack(String name) =>
        array(data[name]).whereType<String>().take(200).toList();
    return ListeningState(
      current: data['current'] == null
          ? null
          : ListenPoint.fromJson(data['current']),
      source: data['source'] as String?,
      roaming: data['roaming'] == true,
      anchors: array(data['anchors'])
          .take(3)
          .map((m) => Track.fromJson(object(m)))
          .where((t) => t.video.isNotEmpty && !t.isLocal)
          .toList(),
      suggested: array(data['suggested']).whereType<String>().toSet(),
      lists: object(data['lists'])
          .map((id, point) => MapEntry(id, ListenPoint.fromJson(point))),
      back: stack('back'),
      forward: stack('forward'),
    );
  }

  Map<String, Object?> toJson() => {
    'current': current,
    'source': source,
    'roaming': roaming,
    if (roaming) 'anchors': anchors,
    if (roaming) 'suggested': suggested.toList(),
    'lists': lists,
    'back': back,
    'forward': forward,
  };

  ListeningState at(Duration position) {
    final old = current;
    if (old == null) return this;
    final point = ListenPoint(old.video, old.part, position);
    return ListeningState(
      current: point,
      source: source,
      roaming: roaming,
      anchors: anchors,
      suggested: suggested,
      lists: {...lists, ?source: point},
      back: back,
      forward: forward,
    );
  }
}
