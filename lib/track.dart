class Track {
  const Track({
    required this.video,
    required this.title,
    this.part = '',
    this.author = '',
    this.cover = '',
    this.seconds = 0,
    this.aid = 0,
    this.favoriteCount,
  });

  factory Track.fromJson(Map<String, Object?> json) {
    final owner = json['author'] ?? json['artist'];
    final pages = json['pages'];
    final index = number(json['currentPageIndex']);
    final page = pages is List && index >= 0 && index < pages.length
        ? object(pages[index])
        : const <String, Object?>{};
    var part = string(json['part'] ?? json['cid']);
    if (part.isEmpty || part == '0') part = string(page['cid']);
    return Track(
      video: string(json['video'] ?? json['id']),
      part: part == '0' ? '' : part,
      title: string(json['title']),
      author: owner is Map ? string(owner['name']) : string(owner),
      cover: webUrl(string(json['cover'] ?? json['coverUrl'])),
      seconds: number(json['seconds'] ?? json['duration']),
      aid: number(json['aid']),
      favoriteCount: parseFavoriteCount(json['favoriteCount']),
    );
  }

  final String video;
  final String part;
  final String title;
  final String author;
  final String cover;
  final int seconds;
  final int aid;
  final int? favoriteCount;

  String get key => part.isEmpty ? video : '$video/$part';
  bool get isLocal => video.startsWith('content://');
  bool matches(Track other) =>
      video == other.video &&
      (part.isEmpty || other.part.isEmpty || part == other.part);

  Map<String, Object?> toJson() => {
    'video': video,
    'part': part,
    'title': title,
    'author': author,
    'cover': cover,
    'seconds': seconds,
    'aid': aid,
    if (favoriteCount != null) 'favoriteCount': favoriteCount,
  };
}

Map<String, Object?> object(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : const <String, Object?>{};

List<Object?> array(Object? value) => value is List ? value : const [];

String string(Object? value) => value?.toString() ?? '';

int number(Object? value) => int.tryParse(string(value)) ?? 0;

int? parseFavoriteCount(Object? value) {
  final count = int.tryParse(string(value));
  return count == null || count < 0 ? null : count;
}

String webUrl(String url) {
  if (url.startsWith('//')) return 'https:$url';
  if (url.startsWith('http://')) return 'https${url.substring(4)}';
  return url;
}
