import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'track.dart';

class BiliException implements Exception {
  const BiliException(this.message);
  final String message;
  @override
  String toString() => message;
}

class BiliLoginRequired extends BiliException {
  const BiliLoginRequired() : super('请先登录 B 站账号');
}

class BiliFavoriteFolder {
  const BiliFavoriteFolder({
    required this.id,
    required this.title,
    required this.count,
    this.followed = false,
  });

  final String id;
  final String title;
  final int count;
  final bool followed;

  String playlistId(String accountId) => 'bili-favorite:$accountId:$id';
}

class BiliFavoriteCatalog {
  const BiliFavoriteCatalog(this.accountId, this.folders, {this.followedError});
  final String accountId;
  final List<BiliFavoriteFolder> folders;
  final String? followedError;
}

class BiliClient {
  BiliClient({http.Client? client}) : _client = client ?? http.Client();

  static const referer = 'https://www.bilibili.com/';
  static const userAgent =
      'Mozilla/5.0 (Linux; Android 15) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/141.0.0.0 Mobile Safari/537.36';

  final http.Client _client;
  String sessionCookie = '';
  String _deviceCookie = '';
  Future<String>? _keyRequest;
  String? _signatureKey;
  DateTime? _keyExpiresAt;

  Map<String, String> get audioHeaders => {
    'Referer': referer,
    'User-Agent': userAgent,
  };

  Future<Map<String, Object?>> _get(
    String path, {
    Map<String, String> query = const {},
    String host = 'api.bilibili.com',
    bool signed = false,
    bool allowSignedOut = false,
  }) async {
    final response = await _request(
      path,
      query: signed ? await _sign(query) : query,
      host: host,
    );
    final result = object(jsonDecode(utf8.decode(response.bodyBytes)));
    final code = number(result['code']);
    if (code != 0 && !(allowSignedOut && code == -101)) {
      throw BiliException('${result['message'] ?? 'B 站请求失败'}（$code）');
    }
    return object(result['data']);
  }

  Future<http.Response> _request(
    String path, {
    String host = 'api.bilibili.com',
    Map<String, String> query = const {},
  }) async {
    final cookie = [
      sessionCookie,
      _deviceCookie,
    ].where((value) => value.isNotEmpty).join('; ');
    final response = await _client
        .get(
          Uri.https(host, path, query),
          headers: {
            ...audioHeaders,
            'Accept': 'application/json',
            if (cookie.isNotEmpty) 'Cookie': cookie,
            if (path.contains('/search/')) 'Origin': referer.substring(0, 24),
          },
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw BiliException('B 站暂时无法连接（HTTP ${response.statusCode}）');
    }
    return response;
  }

  Future<void> _prepareDevice() async {
    if (_deviceCookie.isNotEmpty) return;
    try {
      final device = await _get('/x/frontend/finger/spi');
      _deviceCookie = ['b_3', 'b_4'].indexed
          .where((entry) => string(device[entry.$2]).isNotEmpty)
          .map((entry) => 'buvid${entry.$1 + 3}=${device[entry.$2]}')
          .join('; ');
    } on Exception {
      // View and play requests can still work without anonymous device cookies.
    }
  }

  static const _mixinOrder = [
    46,
    47,
    18,
    2,
    53,
    8,
    23,
    32,
    15,
    50,
    10,
    31,
    58,
    3,
    45,
    35,
    27,
    43,
    5,
    49,
    33,
    9,
    42,
    19,
    29,
    28,
    14,
    39,
    12,
    38,
    41,
    13,
  ];

  Future<String> _loadKey() async {
    final nav = await _get('/x/web-interface/nav', allowSignedOut: true);
    final images = object(nav['wbi_img']);
    String baseName(String field) =>
        Uri.parse(string(images[field])).pathSegments.last.split('.').first;
    final source = baseName('img_url') + baseName('sub_url');
    final key = _mixinOrder.map((index) => source[index]).join();
    _signatureKey = key;
    _keyExpiresAt = DateTime.now().add(const Duration(hours: 3));
    return key;
  }

  Future<Map<String, String>> _sign(Map<String, String> query) async {
    final key = _keyExpiresAt?.isAfter(DateTime.now()) == true
        ? _signatureKey!
        : await (_keyRequest ??= _loadKey().whenComplete(
            () => _keyRequest = null,
          ));
    final invalid = RegExp(r"[!'()*]");
    final fields = <String, String>{
      for (final entry in query.entries)
        entry.key: entry.value.replaceAll(invalid, ''),
      'wts': (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString(),
    };
    final names = fields.keys.toList()..sort();
    final encoded = Uri(
      queryParameters: {for (final name in names) name: fields[name]},
    ).query;
    return {
      ...fields,
      'w_rid': md5.convert(utf8.encode(encoded + key)).toString(),
    };
  }

  Future<List<Track>> search(String keyword) async {
    final direct = RegExp(
      r'^(BV[0-9A-Za-z]{10}|av[0-9]+)$',
      caseSensitive: false,
    ).firstMatch(keyword.trim());
    if (direct != null) return pages(direct.group(0)!);
    await _prepareDevice();
    final query = {'search_type': 'video', 'keyword': keyword, 'page': '1'};
    Map<String, Object?> data;
    try {
      data = await _get(
        '/x/web-interface/wbi/search/type',
        query: query,
        signed: true,
      );
    } on BiliException catch (error) {
      if (!error.message.endsWith('（-412）') &&
          !error.message.endsWith('（-352）')) {
        rethrow;
      }
      data = await _get('/x/web-interface/search/type', query: query);
    }
    final videos = array(data['result']).map(object);
    return [
      for (final video in videos)
        if (string(video['bvid']).isNotEmpty)
          Track(
            video: string(video['bvid']),
            aid: number(video['aid'] ?? video['id']),
            title: _plain(string(video['title'])),
            author: string(video['author']),
            cover: webUrl(string(video['pic'])),
            seconds: _duration(string(video['duration'])),
            favoriteCount: parseFavoriteCount(video['favorites']),
          ),
    ];
  }

  Future<Map<String, Object?>> _view(String video) {
    final query = video.toLowerCase().startsWith('av')
        ? {'aid': video.substring(2)}
        : {'bvid': video};
    return _get('/x/web-interface/view', query: query);
  }

  Future<int?> favoriteCount(String video) async =>
      parseFavoriteCount(object((await _view(video))['stat'])['favorite']);

  Future<List<Track>> pages(String video) async {
    final view = await _view(video);
    final sections = array(view['pages']).map(object).toList();
    final favorites = parseFavoriteCount(object(view['stat'])['favorite']);
    return [
      for (final section in sections)
        Track(
          video: string(view['bvid']),
          part: string(section['cid']),
          aid: number(view['aid']),
          title: sections.length > 1 && string(section['part']).isNotEmpty
              ? string(section['part'])
              : string(view['title']),
          author: string(object(view['owner'])['name']),
          cover: webUrl(string(view['pic'])),
          seconds: number(section['duration']),
          favoriteCount: favorites,
        ),
    ];
  }

  Future<Track> resolve(Track track) async {
    if (track.part.isNotEmpty) return track;
    final sections = await pages(track.video);
    if (sections.isEmpty) throw const BiliException('该投稿没有可播放音频');
    final first = sections.first;
    return Track(
      video: first.video,
      part: first.part,
      aid: first.aid,
      title: track.title.isEmpty ? first.title : track.title,
      author: first.author,
      cover: first.cover,
      seconds: first.seconds,
      favoriteCount: first.favoriteCount ?? track.favoriteCount,
    );
  }

  Future<List<Map<String, Object?>>> subtitles(Track track) async {
    final resolved = await resolve(track);
    final data = await _get(
      '/x/player/v2',
      query: {'bvid': resolved.video, 'cid': resolved.part},
    );
    final entries = array(object(data['subtitle'])['subtitles']).map(object);
    for (final entry in entries) {
      if (number(entry['ai_type']) != 0 ||
          string(entry['lan']).startsWith('ai-')) {
        continue;
      }
      final uri = Uri.tryParse(webUrl(string(entry['subtitle_url'])));
      if (uri == null ||
          uri.scheme != 'https' ||
          !(uri.host.endsWith('.hdslb.com') ||
              uri.host == 'subtitle.bilibili.com')) {
        continue;
      }
      final response = await _client
          .get(uri, headers: audioHeaders)
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        throw const BiliException('投稿字幕暂时无法读取');
      }
      final body = array(
        object(jsonDecode(utf8.decode(response.bodyBytes)))['body'],
      );
      if (body.isNotEmpty) return body.map(object).toList();
    }
    return const [];
  }

  Future<(Uri, int)> audio(Track track, {required int quality}) async {
    final args = {'bvid': track.video, 'cid': track.part, 'qn': '64'};
    final result = await _get(
      '/x/player/playurl',
      query: {...args, 'fnval': '4048'},
    );
    final audio = array(object(result['dash'])['audio']).map(object).toList();
    audio.sort((a, b) => number(b['id']).compareTo(number(a['id'])));
    for (final entry in [
      ...audio.where((item) => number(item['id']) <= quality),
      ...audio.where((item) => number(item['id']) > quality).toList().reversed,
    ]) {
      final url = webUrl(string(entry['baseUrl'] ?? entry['base_url']));
      if (url.isNotEmpty) return (Uri.parse(url), number(entry['id']));
    }
    final progressive = await _get(
      '/x/player/playurl',
      query: {...args, 'fnval': '0'},
    );
    final files = array(progressive['durl']);
    if (files.length == 1) {
      final url = webUrl(string(object(files.single)['url']));
      if (url.isNotEmpty) return (Uri.parse(url), 0);
    }
    throw const BiliException('该投稿没有可用的音频流');
  }

  static const _musicSections = {
    3,
    28,
    29,
    30,
    31,
    59,
    130,
    193,
    243,
    244,
    265,
    266,
    267,
  };

  Future<List<Track>> related(Track track) async {
    final data = object(
      jsonDecode(
        utf8.decode(
          (await _request(
            '/x/web-interface/archive/related',
            query: {'bvid': track.video},
          )).bodyBytes,
        ),
      ),
    );
    if (number(data['code']) != 0) throw const BiliException('暂时无法获取推荐');
    return [
      for (final item in array(data['data']).map(object))
        if (_musicSections.contains(number(item['tid'])) &&
            string(item['bvid']).isNotEmpty &&
            string(item['title']).trim().isNotEmpty)
          Track(
            video: string(item['bvid']),
            title: string(item['title']),
            aid: number(item['aid']),
            author: string(object(item['owner'])['name']),
            cover: webUrl(string(item['pic'])),
            seconds: number(item['duration']),
          ),
    ];
  }

  Future<CommentBatch> comments(Track track, {String offset = ''}) async {
    var aid = track.aid;
    if (aid == 0) {
      final sections = await pages(track.video);
      if (sections.isEmpty) throw const BiliException('该投稿没有可用评论');
      aid = sections.first.aid;
    }
    final result = await _get(
      '/x/v2/reply/wbi/main',
      signed: true,
      query: {
        'type': '1',
        'oid': '$aid',
        'mode': '3',
        'pagination_str': jsonEncode({'offset': offset}),
      },
    );
    final count = <String>{};
    final entries = [
      for (final item in [
        ...array(result['top_replies']),
        ...array(result['replies']),
      ])
        if (count.add(string(object(item)['rpid_str'] ?? object(item)['rpid'])))
          BiliComment.fromJson(object(item)),
    ];
    final cursor = object(result['cursor']);
    return CommentBatch(
      entries,
      cursor['is_end'] == true
          ? ''
          : string(object(cursor['pagination_reply'])['next_offset']),
    );
  }

  Future<Map<String, Object?>> account() =>
      _get('/x/web-interface/nav', allowSignedOut: true);

  Future<({String address, String key})> createLogin() async {
    final data = await _get(
      '/x/passport-login/web/qrcode/generate',
      host: 'passport.bilibili.com',
    );
    return (address: string(data['url']), key: string(data['qrcode_key']));
  }

  Future<({int code, String cookie})> pollLogin(String key) async {
    final response = await _request(
      '/x/passport-login/web/qrcode/poll',
      host: 'passport.bilibili.com',
      query: {'qrcode_key': key},
    );
    final result = object(jsonDecode(utf8.decode(response.bodyBytes)));
    if (number(result['code']) != 0) throw const BiliException('登录请求失败');
    final code = number(object(result['data'])['code']);
    final headers = response.headers['set-cookie'] ?? '';
    final cookies = RegExp(
      r'(?:^|,\s*)(SESSDATA|bili_jct|DedeUserID(?:__ckMd5)?|sid)=([^;]+)',
    ).allMatches(headers).map((item) => '${item[1]}=${item[2]}').join('; ');
    if (code == 0 && !cookies.contains('SESSDATA=')) {
      throw const BiliException('登录已确认，请刷新二维码重试');
    }
    return (code: code, cookie: cookies);
  }

  Future<BiliFavoriteCatalog> favoriteCatalog() async {
    final activeSession = sessionCookie;
    if (activeSession.isEmpty) throw const BiliLoginRequired();
    final profile = await account();
    final owner = string(profile['mid']);
    if (profile['isLogin'] != true ||
        number(owner) <= 0 ||
        sessionCookie != activeSession) {
      throw const BiliLoginRequired();
    }
    final created = await _get(
      '/x/v3/fav/folder/created/list-all',
      query: {'up_mid': owner},
    );
    final folders = <String, BiliFavoriteFolder>{};
    void collect(Object? items, {required bool followed}) {
      for (final item in array(items).map(object)) {
        final id = string(item['id'] ?? item['media_id']);
        final title = string(item['title']);
        if (number(id) <= 0 || title.isEmpty) continue;
        folders.putIfAbsent(
          id,
          () => BiliFavoriteFolder(
            id: id,
            title: title,
            count: number(item['media_count']),
            followed: followed,
          ),
        );
      }
    }

    collect(created['list'], followed: false);
    String? followedError;
    try {
      for (var page = 1; ; page++) {
        final count = folders.length;
        final data = await _get(
          '/x/v3/fav/folder/collected/list',
          query: {
            'up_mid': owner,
            'pn': '$page',
            'ps': '20',
            'platform': 'web',
          },
        );
        final items = array(data['list']);
        collect(items, followed: true);
        final hasMore =
            data['has_more'] == true ||
            data['has_more'] == 1 ||
            (data['has_more'] == null &&
                (number(data['count']) > page * 20 || items.length >= 20));
        if (!hasMore ||
            items.isEmpty ||
            (page > 1 && folders.length == count)) {
          break;
        }
      }
    } on Exception {
      followedError = '暂时无法读取已收藏的收藏夹';
    }
    if (sessionCookie != activeSession) throw const BiliLoginRequired();
    return BiliFavoriteCatalog(
      owner,
      folders.values.toList(),
      followedError: followedError,
    );
  }

  Future<List<Track>> favoriteFolder(String id) async {
    final tracks = <Track>[];
    final seen = <String>{};
    for (var page = 1; ; page++) {
      final data = await _get(
        '/x/v3/fav/resource/list',
        query: {'media_id': id, 'pn': '$page', 'ps': '20', 'platform': 'web'},
      );
      final entries = array(data['medias']);
      final countBeforePage = seen.length;
      for (final item in entries.map(object)) {
        final video = string(item['bvid']);
        if (video.isEmpty ||
            !seen.add(video) ||
            number(item['attr']) & 1 != 0) {
          continue;
        }
        tracks.add(
          Track(
            video: video,
            title: string(item['title']),
            aid: number(item['id']),
            cover: webUrl(string(item['cover'])),
            seconds: number(item['duration']),
            author: string(object(item['upper'])['name']),
          ),
        );
      }
      final hasMore = data['has_more'] == true || data['has_more'] == 1;
      if (!hasMore) return tracks;
      if (entries.isEmpty || (page > 1 && countBeforePage == seen.length)) {
        throw const BiliException('收藏夹分页响应不完整，请重试');
      }
    }
  }

  static String _plain(String title) => title
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&');

  static int _duration(String input) =>
      input.split(':').fold(0, (seconds, part) => seconds * 60 + number(part));
}

class BiliComment {
  BiliComment.fromJson(Map<String, Object?> json)
    : id = string(json['rpid_str'] ?? json['rpid']),
      user = string(object(json['member'])['uname']),
      body = string(object(json['content'])['message']),
      likes = number(json['like']),
      epochSeconds = number(json['ctime']);

  final String id;
  final String user;
  final String body;
  final int likes;
  final int epochSeconds;
}

class CommentBatch {
  const CommentBatch(this.rows, this.next);
  final List<BiliComment> rows;
  final String next;
}
