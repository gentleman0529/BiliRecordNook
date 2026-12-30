import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'track.dart';

enum RoamStyle {
  similar('相似', '贴近起点歌曲，优先相似的曲目和作者'),
  balanced('平衡', '兼顾熟悉的风格和新的发现'),
  explore('探索', '少一点相似，多发现没听过的作者');

  const RoamStyle(this.label, this.description);
  final String label;
  final String description;
}

/// Device-local feedback stays out of library exports and network requests.
class RoamPreferences {
  RoamPreferences(this._store);
  final SharedPreferencesAsync _store;
  static const _key = 'roam_preferences_v1';
  RoamStyle style = RoamStyle.balanced;
  final _hidden = <String>{};
  final _skips = <String, String>{};
  Future<void> _pending = Future.value();

  bool hidden(Track track) => _hidden.contains(track.video);
  bool skipped(Track track) => _skips.containsKey(track.video);
  int get hiddenCount => _hidden.length;
  int get skipCount => _skips.length;
  int authorSkips(String author) =>
      author.isEmpty ? 0 : _skips.values.where((v) => v == author).length;

  Future<void> load() async {
    final raw = await _store.getString(_key);
    if (raw == null) return;
    try {
      final map = object(jsonDecode(raw));
      style =
          RoamStyle.values.where((s) => s.name == map['style']).firstOrNull ??
          RoamStyle.balanced;
      _hidden.addAll(array(map['hidden']).whereType<String>().take(500));
      for (final e in object(map['skips']).entries.take(40)) {
        if (e.value is String) _skips[e.key] = e.value as String;
      }
    } on FormatException {
      // A damaged feedback record must never prevent playback.
    }
  }

  Future<void> select(RoamStyle value) {
    style = value;
    return _save();
  }

  Future<void> hide(Track track) {
    _hidden.add(track.video);
    if (_hidden.length > 500) _hidden.remove(_hidden.first);
    return _save();
  }

  Future<void> unhide(Track track) {
    _hidden.remove(track.video);
    return _save();
  }

  Future<void> skip(Track track) {
    _skips.remove(track.video);
    _skips[track.video] = track.author;
    if (_skips.length > 40) _skips.remove(_skips.keys.first);
    return _save();
  }

  Future<void> clearFeedback() {
    _hidden.clear();
    _skips.clear();
    return _save();
  }

  Future<void> _save() {
    final snapshot = jsonEncode({
      'style': style.name,
      'hidden': _hidden.toList(),
      'skips': _skips,
    });
    final write = _pending.then((_) => _store.setString(_key, snapshot));
    _pending = write.catchError((Object _) {});
    return write;
  }
}
