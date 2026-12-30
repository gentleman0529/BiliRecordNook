import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'bili_client.dart';
import 'bili_sync_screen.dart';
import 'music_library.dart';
import 'music_panels.dart';
import 'music_player.dart';
import 'track.dart';

const _recentlyPlayed = '最近播放';
const wideLayoutWidth = 600.0;

enum MusicPalette {
  coral('珊瑚红', Color(0xffd45e53)),
  sky('天蓝', Color(0xff247cbc)),
  teal('松石绿', Color(0xff008675)),
  lavender('薰衣草紫', Color(0xff795bbd)),
  amber('琥珀金', Color(0xffaa6e12));

  const MusicPalette(this.label, this.seed);
  final String label;
  final Color seed;
}

typedef BiliProfile = ({String name, String avatar});

class AppModel extends ChangeNotifier {
  Track? get roamingSeed => library.data.history
      .followedBy(library.data.favorites)
      .followedBy(library.data.playlists.expand((playlist) => playlist.tracks))
      .where(
        (track) =>
            !track.isLocal &&
            !library.roam.hidden(track) &&
            !library.roam.skipped(track),
      )
      .firstOrNull;

  AppModel(this.player, this.library, this.api);
  final MusicPlayer player;
  final MusicLibrary library;
  final BiliClient api;
  MusicPalette _palette = MusicPalette.coral;
  ThemeMode _themeMode = ThemeMode.dark;
  BiliProfile? _biliProfile;
  Future<BiliProfile?>? _profileRequest;
  BiliProfile? get biliProfile => _biliProfile;
  MusicPalette get palette => _palette;
  ThemeMode get themeMode => _themeMode;
  SharedPreferencesAsync get preferences => library.preferences;

  Future<void> restore() async {
    final paletteName = await preferences.getString('theme_palette');
    _palette =
        MusicPalette.values
            .where((item) => item.name == paletteName)
            .firstOrNull ??
        MusicPalette.coral;
    _themeMode = await preferences.getBool('theme_dark') == false
        ? ThemeMode.light
        : ThemeMode.dark;
    if (api.sessionCookie.isNotEmpty) {
      unawaited(
        refreshBiliProfile().then<void>((_) {}, onError: (Object _) {}),
      );
    }
  }

  Future<BiliProfile?> refreshBiliProfile() {
    final cookie = api.sessionCookie;
    if (cookie.isEmpty) return Future.value(null);
    if (_profileRequest case final pending?) return pending;
    late final Future<BiliProfile?> request;
    request = api
        .account()
        .then((info) {
          if (_profileRequest != request || api.sessionCookie != cookie) {
            return null;
          }
          final BiliProfile? profile = info['isLogin'] == true
              ? (
                  name: string(info['uname']),
                  avatar: webUrl(string(info['face'])),
                )
              : null;
          _biliProfile = profile;
          notifyListeners();
          return profile;
        })
        .whenComplete(() {
          if (_profileRequest == request) _profileRequest = null;
        });
    return _profileRequest = request;
  }

  Future<void> changePalette(MusicPalette value) async {
    if (_palette == value) return;
    _palette = value;
    notifyListeners();
    await preferences.setString('theme_palette', value.name);
  }

  Future<void> changeBrightness(bool dark) async {
    final mode = dark ? ThemeMode.dark : ThemeMode.light;
    if (_themeMode == mode) return;
    _themeMode = mode;
    notifyListeners();
    await preferences.setBool('theme_dark', dark);
  }

  Future<void> storeSession(String cookie) async {
    if (cookie.isEmpty) {
      await preferences.remove('bili_session');
    } else {
      await preferences.setString('bili_session', cookie);
    }
    if (api.sessionCookie != cookie) {
      api.sessionCookie = cookie;
      _profileRequest = null;
      _biliProfile = null;
    }
    notifyListeners();
  }
}

void message(BuildContext context, String text) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

String timeLabel(int seconds) {
  final remainder = (seconds % 60).toString().padLeft(2, '0');
  return '${seconds ~/ 60}:$remainder';
}

String favoriteCountLabel(int count) {
  if (count >= 100000000) {
    return '收藏 ${(count / 100000000).toStringAsFixed(1)}亿';
  }
  if (count >= 10000) return '收藏 ${(count / 10000).toStringAsFixed(1)}万';
  return '收藏 $count';
}

Future<void> openTrack(
  BuildContext context,
  AppModel model,
  Track track,
) async {
  if (model.player.now?.matches(track) != true) {
    unawaited(model.player.playTrack(track));
  }
  await _showNowPlaying(context, model);
}

Future<void> _showNowPlaying(BuildContext context, AppModel model) =>
    Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => NowPlaying(model: model)));

Future<String?> textPrompt(
  BuildContext context,
  String title,
  String label, {
  String initial = '',
}) async {
  final result = await showDialog<String>(
    context: context,
    builder: (dialogContext) => _TextDialog(title, label, initial),
  );
  if (result == null || result.trim().isEmpty) return null;
  return result.trim();
}

class _TextDialog extends StatefulWidget {
  const _TextDialog(this.title, this.label, this.initial);
  final String title;
  final String label;
  final String initial;
  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final controller = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: controller,
      autofocus: true,
      decoration: InputDecoration(labelText: widget.label),
      onSubmitted: (value) => Navigator.pop(context, value),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, controller.text),
        child: const Text('确定'),
      ),
    ],
  );
}

class MusicHome extends StatefulWidget {
  const MusicHome({super.key, required this.model});
  final AppModel model;
  @override
  State<MusicHome> createState() => _MusicHomeState();
}

class _MusicHomeState extends State<MusicHome> with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      model.player.checkpoint();
    }
  }

  int selected = 0;
  AppModel get model => widget.model;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    platform.setMethodCallHandler((call) async {
      if (call.method == 'widgetTap') await _takeWidgetTap();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_takeWidgetTap());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    platform.setMethodCallHandler(null);
    super.dispose();
  }

  Future<void> _takeWidgetTap() async {
    final String? target;
    try {
      target = await platform.invokeMethod<String>('takeWidgetDestination');
    } on MissingPluginException {
      return;
    }
    if (!mounted ||
        !const {'search', 'favorites', 'history', 'roam'}.contains(target)) {
      return;
    }
    final nav = Navigator.of(context);
    nav.popUntil((route) => route.isFirst);
    final seed = model.roamingSeed;
    final resumeRoam = model.player.roaming && model.player.now != null;
    final search =
        target == 'search' || (target == 'roam' && !resumeRoam && seed == null);
    setState(() => selected = search ? 1 : 0);
    if (search) return;
    if (target == 'roam') {
      if (resumeRoam) {
        if (!model.player.playing) await model.player.play();
      } else {
        await model.player.startRoaming(seed!);
      }
      return;
    }
    final list = target == 'favorites'
        ? LibraryList.favorites
        : LibraryList.history;
    await nav.push<void>(
      MaterialPageRoute(
        builder: (_) => LibraryTracks(model: model, list: list),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= wideLayoutWidth;
    const destinations = [
      NavigationDestination(
        icon: Icon(Icons.library_music_outlined),
        selectedIcon: Icon(Icons.library_music_rounded),
        label: '音乐库',
      ),
      NavigationDestination(icon: Icon(Icons.search_rounded), label: '搜索'),
      NavigationDestination(
        icon: Icon(Icons.settings_outlined),
        selectedIcon: Icon(Icons.settings_rounded),
        label: '设置',
      ),
    ];
    void select(int index) => setState(() => selected = index);

    return Scaffold(
      appBar: AppBar(
        title: Text(destinations[selected].label),
        actions: [
          if (selected == 0)
            IconButton(
              tooltip: '新建歌单',
              icon: const Icon(Icons.playlist_add_rounded),
              onPressed: () async {
                final name = await textPrompt(context, '新建歌单', '歌单名称');
                if (name != null) await model.library.addPlaylist(name);
              },
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Row(
          children: [
            if (wide)
              NavigationRail(
                selectedIndex: selected,
                onDestinationSelected: select,
                labelType: NavigationRailLabelType.all,
                scrollable: true,
                destinations: [
                  for (final destination in destinations)
                    NavigationRailDestination(
                      icon: destination.icon,
                      selectedIcon: destination.selectedIcon,
                      label: Text(destination.label),
                    ),
                ],
              ),
            Expanded(
              key: const ValueKey('music-tabs'),
              child: IndexedStack(
                index: selected,
                children: [
                  LibraryScreen(model: model, onSearch: () => select(1)),
                  TrackSearch(model: model),
                  SettingsScreen(model: model),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SafeArea(
            top: false,
            bottom: wide,
            child: MiniPlayer(model: model),
          ),
          if (!wide)
            NavigationBar(
              selectedIndex: selected,
              onDestinationSelected: select,
              destinations: destinations,
            ),
        ],
      ),
    );
  }
}

class LibraryScreen extends StatelessWidget {
  const LibraryScreen({super.key, required this.model, required this.onSearch});
  final AppModel model;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model.library,
    builder: (context, _) {
      final library = model.library;
      final data = library.data;
      final colors = Theme.of(context).colorScheme;
      final player = model.player;
      void enterRoaming({required bool details}) {
        final seed = model.roamingSeed;
        if (player.roaming && player.now != null) {
          if (!details) unawaited(player.toggle());
        } else if (seed != null) {
          unawaited(player.startRoaming(seed));
        } else {
          onSearch();
          return;
        }
        if (details) unawaited(_showNowPlaying(context, model));
      }

      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          if (library.loadError != null)
            ListTile(
              leading: const Icon(Icons.error_outline),
              title: Text(library.loadError!),
            ),
          Card.filled(
            color: colors.secondaryContainer,
            margin: const EdgeInsets.only(bottom: 16),
            clipBehavior: Clip.antiAlias,
            child: ListenableBuilder(
              listenable: player.changed,
              builder: (context, _) {
                final current = player.roaming ? player.now : null;
                final song = current ?? model.roamingSeed;
                final playing = current != null && player.playing;
                return ListTile(
                  contentPadding: const EdgeInsets.all(12),
                  leading: MediaQuery.sizeOf(context).width < 335
                      ? null
                      : song == null
                      ? const SizedBox(
                          width: 60,
                          height: 60,
                          child: Icon(Icons.explore_outlined, size: 32),
                        )
                      : Cover(track: song, size: 60),
                  title: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    children: [
                      const Text('漫游'),
                      Text(
                        library.roam.style.label,
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(color: colors.onSecondaryContainer),
                      ),
                    ],
                  ),
                  subtitle: Text(
                    song?.title ?? '先找一首歌作为起点',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: '漫游偏好',
                        onPressed: () => showRoamOptions(context, model),
                        icon: const Icon(Icons.tune_rounded),
                      ),
                      IconButton.filled(
                        tooltip: song == null
                            ? '搜索起点歌曲'
                            : current == null
                            ? '开始漫游'
                            : playing
                            ? '暂停漫游'
                            : '继续漫游',
                        onPressed: () => enterRoaming(details: false),
                        icon: Icon(
                          song == null
                              ? Icons.search_rounded
                              : playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                        ),
                      ),
                    ],
                  ),
                  onTap: () => enterRoaming(details: true),
                );
              },
            ),
          ),
          Card(
            margin: EdgeInsets.zero,
            elevation: 0,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                _entry(
                  context,
                  '我喜欢的音乐',
                  '${data.favorites.length} 首歌曲',
                  Icons.favorite_border_rounded,
                  LibraryList.favorites,
                ),
                _entry(
                  context,
                  _recentlyPlayed,
                  '${data.history.length} 首歌曲',
                  Icons.history_rounded,
                  LibraryList.history,
                ),
                _entry(
                  context,
                  '离线缓存',
                  '${library.cached.length} 首歌曲',
                  Icons.download_outlined,
                  LibraryList.downloads,
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: Text(
                  '歌单',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              TextButton.icon(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => BiliSyncScreen(model: model),
                  ),
                ),
                icon: const Icon(Icons.sync_rounded),
                label: const Text('B 站同步'),
              ),
            ],
          ),
          if (data.playlists.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('还没有歌单'),
                  TextButton(
                    onPressed: onSearch,
                    child: const Text('搜索 B 站音乐'),
                  ),
                ],
              ),
            ),
          for (final playlist in data.playlists)
            ListTile(
              leading: const Icon(Icons.queue_music_rounded),
              title: Text(playlist.name),
              subtitle: Text('${playlist.tracks.length} 首歌曲'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => LibraryTracks(
                    model: model,
                    list: LibraryList.named,
                    id: playlist.id,
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );

  Widget _entry(
    BuildContext context,
    String label,
    String subtitle,
    IconData icon,
    LibraryList list,
  ) => ListTile(
    leading: Icon(icon),
    title: Text(label),
    subtitle: Text(subtitle),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: () => Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => LibraryTracks(model: model, list: list),
      ),
    ),
  );
}

enum LibraryList { favorites, history, downloads, named }

class LibraryTracks extends StatefulWidget {
  const LibraryTracks({
    super.key,
    required this.model,
    required this.list,
    this.id,
  });
  final AppModel model;
  final LibraryList list;
  final String? id;
  @override
  State<LibraryTracks> createState() => _LibraryTracksState();
}

class _LibraryTracksState extends State<LibraryTracks> {
  final _scroll = ScrollController();
  final _resumeKey = GlobalKey();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _locate(int index, double extent) {
    final tile = _resumeKey.currentContext?.findRenderObject() as RenderBox?;
    if (tile == null || !_scroll.hasClients) return;
    final scrollable = Scrollable.of(_resumeKey.currentContext!);
    final viewport = scrollable.context.findRenderObject() as RenderBox;
    final bottom = tile
        .localToGlobal(Offset(0, tile.size.height), ancestor: viewport)
        .dy;
    final pos = _scroll.position;
    final target =
        pos.pixels +
        bottom +
        index * extent -
        (pos.viewportDimension - extent) / 2;
    _scroll.animateTo(
      target.clamp(0.0, pos.maxScrollExtent),
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  final selected = <String>{};
  bool selection = false;
  AppModel get model => widget.model;

  @override
  Widget build(BuildContext context) {
    final library = model.library;
    return ListenableBuilder(
      listenable: Listenable.merge([library, model.player.changed]),
      builder: (context, _) {
        final data = library.data;
        final playlist = data.playlists
            .where((entry) => entry.id == widget.id)
            .firstOrNull;
        final favorites = widget.list == LibraryList.favorites;
        final downloads = widget.list == LibraryList.downloads;
        final canTransfer = favorites || playlist != null;
        final source = switch (widget.list) {
          LibraryList.favorites => 'favorites',
          LibraryList.named => 'list:${widget.id}',
          LibraryList.downloads => 'downloads',
          LibraryList.history => null,
        };
        final (title, tracks) = switch (widget.list) {
          LibraryList.favorites => ('我喜欢的音乐', data.favorites),
          LibraryList.history => (_recentlyPlayed, data.history),
          LibraryList.downloads => (
            '离线缓存',
            library.cached.map((entry) => entry.track).toList(),
          ),
          LibraryList.named => (
            playlist?.name ?? '歌单',
            playlist?.tracks ?? <Track>[],
          ),
        };
        final mark = data.listening.lists[source];
        final markedIndex = mark?.findIn(tracks) ?? -1;
        final extent = (64.0 * MediaQuery.textScalerOf(context).scale(14) / 14)
            .clamp(64.0, double.infinity);
        final active =
            markedIndex >= 0 &&
            source == data.listening.source &&
            model.player.now?.matches(tracks[markedIndex]) == true;
        return Scaffold(
          appBar: AppBar(
            title: Text(selection ? '已选 ${selected.length} 首' : title),
            leading: selection
                ? IconButton(
                    tooltip: '退出多选',
                    icon: const Icon(Icons.close),
                    onPressed: () => setState(() {
                      selection = false;
                      selected.clear();
                    }),
                  )
                : null,
            actions: selection
                ? [
                    if (!downloads)
                      IconButton(
                        tooltip: '同音源设置',
                        onPressed: selected.length == 1 || selected.length == 2
                            ? () => _editSources(tracks)
                            : null,
                        icon: const Icon(Icons.link_rounded),
                      ),
                    IconButton(
                      tooltip: '全选',
                      onPressed: () => setState(() {
                        if (selected.length == tracks.length) {
                          selected.clear();
                        } else {
                          selected.addAll(tracks.map((track) => track.key));
                        }
                      }),
                      icon: const Icon(Icons.select_all_rounded),
                    ),
                    IconButton(
                      tooltip: '加入歌单',
                      onPressed: selected.isEmpty
                          ? null
                          : () => addTracksToPlaylist(
                              context,
                              model,
                              tracks
                                  .where(
                                    (track) => selected.contains(track.key),
                                  )
                                  .toList(),
                              ignoreId: playlist?.id,
                              fromFavorites: favorites,
                            ),
                      icon: const Icon(Icons.playlist_add_rounded),
                    ),
                    if (!downloads)
                      IconButton(
                        tooltip: '缓存所选',
                        onPressed: selected.isEmpty
                            ? null
                            : () async {
                                final requested = tracks.where(
                                  (track) => selected.contains(track.key),
                                );
                                var count = 0;
                                for (final track in requested) {
                                  if (track.isLocal ||
                                      library.localFile(track) != null) {
                                    continue;
                                  }
                                  try {
                                    await model.player.download(track);
                                    count++;
                                  } catch (error) {
                                    if (context.mounted) {
                                      message(
                                        context,
                                        '已缓存 $count 首，随后失败：$error',
                                      );
                                    }
                                    return;
                                  }
                                }
                                if (context.mounted) {
                                  message(context, '已缓存 $count 首');
                                }
                              },
                        icon: const Icon(Icons.download_rounded),
                      ),
                    if (downloads)
                      IconButton(
                        tooltip: '删除所选',
                        onPressed: selected.isEmpty
                            ? null
                            : () => _removeSelected(context, null),
                        icon: const Icon(Icons.delete_outline_rounded),
                      ),
                    if (canTransfer)
                      PopupMenuButton<String>(
                        tooltip: '歌单选项',
                        onSelected: (action) async {
                          if (action == 'remove') {
                            await _removeSelected(context, playlist);
                            return;
                          }
                          final moved = await addTracksToPlaylist(
                            context,
                            model,
                            tracks
                                .where((track) => selected.contains(track.key))
                                .toList(),
                            ignoreId: playlist?.id,
                            fromFavorites: favorites,
                            move: true,
                          );
                          if (moved && mounted) {
                            setState(() {
                              selected.clear();
                              selection = false;
                            });
                          }
                        },
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'transfer',
                            enabled: selected.isNotEmpty,
                            child: const Text('批量转移'),
                          ),
                          PopupMenuItem(
                            value: 'remove',
                            enabled: selected.isNotEmpty,
                            child: const Text('移除所选'),
                          ),
                        ],
                      ),
                  ]
                : [
                    if (downloads) _offlineMenu(context, tracks),
                    if (canTransfer)
                      PopupMenuButton<String>(
                        tooltip: '歌单选项',
                        onSelected: (action) async {
                          if (action == 'transfer') {
                            setState(() => selection = true);
                            return;
                          }
                          if (playlist == null) return;
                          if (action == 'edit') {
                            final name = await textPrompt(
                              context,
                              '重命名歌单',
                              '歌单名称',
                              initial: playlist.name,
                            );
                            if (name != null) {
                              await library.savePlaylist(
                                NamedPlaylist(
                                  playlist.id,
                                  name,
                                  playlist.tracks,
                                ),
                              );
                            }
                          } else if (action == 'order') {
                            await Navigator.of(context).push<void>(
                              MaterialPageRoute(
                                builder: (_) => _ReorderTracks(
                                  playlist.tracks,
                                  (ordered) => library.savePlaylist(
                                    NamedPlaylist(
                                      playlist.id,
                                      playlist.name,
                                      ordered,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          } else {
                            final confirmed = await showDialog<bool>(
                              context: context,
                              builder: (dialog) => AlertDialog(
                                title: const Text('删除歌单'),
                                content: Text('删除「${playlist.name}」？'),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(dialog),
                                    child: const Text('取消'),
                                  ),
                                  FilledButton(
                                    onPressed: () =>
                                        Navigator.pop(dialog, true),
                                    child: const Text('删除'),
                                  ),
                                ],
                              ),
                            );
                            if (confirmed == true && context.mounted) {
                              await library.removePlaylist(playlist.id);
                              if (context.mounted) Navigator.pop(context);
                            }
                          }
                        },
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'transfer',
                            enabled: tracks.isNotEmpty,
                            child: const Text('批量转移'),
                          ),
                          if (playlist != null) ...const [
                            PopupMenuItem(value: 'edit', child: Text('重命名')),
                            PopupMenuItem(value: 'order', child: Text('调整顺序')),
                            PopupMenuItem(value: 'delete', child: Text('删除歌单')),
                          ],
                        ],
                      ),
                  ],
          ),
          body: CustomScrollView(
            controller: _scroll,
            slivers: [
              if (!selection && tracks.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilledButton.icon(
                          onPressed: () =>
                              model.player.playList(tracks, source: source),
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: const Text('播放全部'),
                        ),
                        OutlinedButton.icon(
                          icon: Icon(modeIcon(model.player.mode)),
                          onPressed: () => model.player.changeMode(
                            model.player.mode == PlayMode.shuffle
                                ? PlayMode.sequence
                                : PlayMode.shuffle,
                          ),
                          label: Text(model.player.mode.label),
                        ),
                      ],
                    ),
                  ),
                ),
              if (!selection &&
                  markedIndex >= 0 &&
                  source != null &&
                  mark != null)
                SliverToBoxAdapter(
                  child: _ResumeTile(
                    key: _resumeKey,
                    index: markedIndex,
                    title: tracks[markedIndex].title,
                    position: mark.position,
                    playing: active && model.player.playing,
                    locate: () => _locate(markedIndex, extent),
                    toggle: () => active && model.player.playing
                        ? model.player.pause()
                        : model.player.resumeList(tracks, source),
                  ),
                ),
              if (tracks.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: Text('还没有歌曲')),
                ),
              SliverFixedExtentList.builder(
                itemExtent: extent,
                itemCount: tracks.length,
                itemBuilder: (context, index) {
                  final track = tracks[index];
                  void toggle() => setState(() {
                    selection = true;
                    if (!selected.remove(track.key)) selected.add(track.key);
                  });
                  final Future<void> Function()? remove = switch (widget.list) {
                    LibraryList.named when playlist != null =>
                      () => library.savePlaylist(
                        NamedPlaylist(
                          playlist.id,
                          playlist.name,
                          playlist.tracks
                              .where((item) => !track.matches(item))
                              .toList(),
                        ),
                      ),
                    LibraryList.downloads => () async {
                      final file = library.localFile(track);
                      if (file != null) await library.removeFile(file);
                    },
                    _ => null,
                  };
                  return SongRow(
                    track: track,
                    index: index,
                    highlighted: markedIndex == index,
                    selected: selection ? selected.contains(track.key) : null,
                    onPlay: selection
                        ? toggle
                        : () => model.player.playFromList(
                            tracks,
                            index,
                            source: source,
                            details: false,
                          ),
                    onDetails: selection
                        ? toggle
                        : () {
                            unawaited(
                              model.player.playFromList(
                                tracks,
                                index,
                                source: source,
                                details: true,
                              ),
                            );
                            unawaited(_showNowPlaying(context, model));
                          },
                    onLongPress: toggle,
                    onActions: () => showTrackActions(
                      context,
                      model,
                      track,
                      onRemove: remove,
                    ),
                  );
                },
              ),
            ],
          ),
          bottomNavigationBar: SafeArea(
            top: false,
            child: MiniPlayer(model: model),
          ),
        );
      },
    );
  }

  Future<void> _editSources(List<Track> tracks) async {
    final library = model.library;
    final chosen = tracks
        .where((track) => selected.contains(track.key))
        .toList();
    final links = library.data.alternateSources;
    if (chosen.length == 1) {
      final track = chosen.single;
      if (!links.containsKey(track.key) && !links.containsValue(track.key)) {
        message(context, '请选择两首歌曲来关联同一音源');
        return;
      }
      final confirm = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('解除同音源关联？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('解除'),
            ),
          ],
        ),
      );
      if (confirm == true && mounted) await library.unlinkSource(track);
      return;
    }
    if (chosen.length != 2 || chosen.first.key == chosen.last.key) return;
    final preferred = await showDialog<Track>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('设为同一音源，选择常用版本'),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text('两条歌曲均保留，随机播放时算一首。设定会替换所选歌曲已有的同音源关联。'),
          ),
          for (final track in chosen)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, track),
              child: ListTile(
                title: Text(track.title),
                subtitle: Text(track.author),
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('暂不关联'),
          ),
        ],
      ),
    );
    if (preferred == null || !mounted) return;
    await library.linkSources(
      preferred,
      chosen.first == preferred ? chosen.last : chosen.first,
    );
    if (mounted) message(context, '已关联为同一音源');
  }

  PopupMenuButton<String> _offlineMenu(
    BuildContext context,
    List<Track> tracks,
  ) => PopupMenuButton<String>(
    tooltip: '离线缓存选项',
    itemBuilder: (_) => [
      PopupMenuItem(
        value: 'delete',
        enabled: tracks.isNotEmpty,
        child: const Text('批量删除'),
      ),
      const PopupMenuItem(value: 'scan', child: Text('扫描本地文件')),
      PopupMenuItem(
        value: 'order',
        enabled: tracks.length > 1,
        child: const Text('调整顺序'),
      ),
    ],
    onSelected: (action) async {
      switch (action) {
        case 'delete':
          setState(() => selection = true);
        case 'scan':
          await _scanAudio(context);
        case 'order':
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) =>
                  _ReorderTracks(tracks, model.library.reorderCache),
            ),
          );
      }
    },
  );

  Future<void> _scanAudio(BuildContext context) async {
    final library = model.library;
    try {
      final scanned = await platform.invokeListMethod<Object?>(
        'scanLocalAudio',
      );
      if (scanned == null) return;
      final found = <LocalAudio>[];
      for (final item in scanned.map(object)) {
        final uri = Uri.tryParse(string(item['uri']));
        if (uri == null || uri.scheme != 'content') continue;
        final path = uri.toString();
        final track = Track(video: path, title: string(item['title']));
        found.add(LocalAudio(track, path, 0, number(item['bytes'])));
      }
      final added = await library.addScannedAudio(found);
      if (context.mounted) {
        message(
          context,
          found.isEmpty ? '所选目录没有找到音频' : '已扫描 ${found.length} 个音频，新增 $added 首',
        );
      }
    } catch (error) {
      if (context.mounted) message(context, '扫描失败：$error');
    }
  }

  Future<void> _removeSelected(
    BuildContext context,
    NamedPlaylist? playlist,
  ) async {
    final keys = Set.of(selected);
    final downloads = widget.list == LibraryList.downloads;
    final accept = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(downloads ? '批量删除缓存' : '移除所选歌曲'),
        content: Text(
          downloads
              ? '从离线缓存移除所选的 ${keys.length} 首？本地扫描导入的原文件会保留。'
              : '移除已选的 ${keys.length} 首歌曲？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(downloads ? '删除' : '移除'),
          ),
        ],
      ),
    );
    if (!mounted || accept != true) return;
    final library = model.library;
    if (downloads) {
      try {
        await library.removeCachedTracks(keys);
      } catch (error) {
        if (context.mounted) message(context, '无法完整删除缓存：$error');
      }
    } else if (playlist == null) {
      await library.update(
        favorites: library.data.favorites
            .where((item) => !keys.contains(item.key))
            .toList(),
      );
    } else {
      final latest = library.data.playlists
          .where((entry) => entry.id == playlist.id)
          .firstOrNull;
      if (latest == null) return;
      await library.savePlaylist(
        NamedPlaylist(
          latest.id,
          latest.name,
          latest.tracks.where((item) => !keys.contains(item.key)).toList(),
        ),
      );
    }
    if (mounted) {
      setState(() {
        selected.clear();
        selection = false;
      });
    }
  }
}

class _ResumeTile extends StatelessWidget {
  const _ResumeTile({
    super.key,
    required this.index,
    required this.title,
    required this.position,
    required this.playing,
    required this.locate,
    required this.toggle,
  });
  final int index;
  final String title;
  final Duration position;
  final bool playing;
  final VoidCallback locate;
  final VoidCallback toggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ink = colors.onPrimaryContainer;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Material(
        color: colors.primaryContainer,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            Expanded(
              child: Tooltip(
                message: '定位到第 ${index + 1} 首',
                child: InkWell(
                  onTap: locate,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Icon(Icons.my_location_rounded, size: 18, color: ink),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '上次听到 · 第 ${index + 1} 首 · ${timeLabel(position.inSeconds)}',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: ink,
                                ),
                              ),
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  color: ink,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: ink),
              icon: Icon(
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              ),
              label: Text(playing ? '暂停' : '继续播放'),
              onPressed: toggle,
            ),
            const SizedBox(width: 4),
          ],
        ),
      ),
    );
  }
}

class _ReorderTracks extends StatefulWidget {
  const _ReorderTracks(this.tracks, this.onSave);
  final List<Track> tracks;
  final Future<void> Function(List<Track>) onSave;
  @override
  State<_ReorderTracks> createState() => _ReorderTracksState();
}

class _ReorderTracksState extends State<_ReorderTracks> {
  late final tracks = List.of(widget.tracks);
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('调整顺序'),
      actions: [
        TextButton(
          onPressed: () async {
            try {
              await widget.onSave(tracks);
              if (context.mounted) Navigator.pop(context);
            } catch (error) {
              if (context.mounted) message(context, '调整顺序失败：$error');
            }
          },
          child: const Text('保存'),
        ),
      ],
    ),
    body: ReorderableListView.builder(
      buildDefaultDragHandles: false,
      itemCount: tracks.length,
      onReorderItem: (from, to) =>
          setState(() => tracks.insert(to, tracks.removeAt(from))),
      itemBuilder: (context, index) {
        final track = tracks[index];
        return ListTile(
          key: ValueKey('${track.key}-$index'),
          title: Text(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(track.author),
          trailing: ReorderableDragStartListener(
            index: index,
            child: const Icon(Icons.drag_handle_rounded),
          ),
        );
      },
    ),
  );
}

class TrackSearch extends StatefulWidget {
  const TrackSearch({super.key, required this.model});
  final AppModel model;
  @override
  State<TrackSearch> createState() => _TrackSearchState();
}

class _TrackSearchState extends State<TrackSearch> {
  final text = TextEditingController();
  List<Track> results = [];
  bool loading = false;
  bool searched = false;
  String? error;
  int request = 0;
  String? pendingQuery;

  void _clearSearch() {
    text.clear();
    setState(() {
      request++;
      pendingQuery = null;
      loading = false;
      searched = false;
      error = null;
      results = [];
    });
  }

  Future<void> _search(String input) async {
    final query = input.trim();
    if (query.isEmpty || query == pendingQuery) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final run = ++request;
    setState(() {
      loading = true;
      pendingQuery = query;
      results = [];
      searched = false;
      error = null;
    });
    try {
      final tracks = await widget.model.api.search(query);
      if (!mounted || request != run) return;
      setState(() {
        results = tracks;
        pendingQuery = null;
        loading = false;
        searched = true;
      });
    } catch (failure) {
      if (!mounted || request != run) return;
      setState(() {
        error = failure.toString();
        pendingQuery = null;
        loading = false;
      });
    }
  }

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        child: SearchBar(
          hintText: '搜索歌曲、UP 主、BV / AV 号',
          controller: text,
          onChanged: (value) {
            if (value.isEmpty) _clearSearch();
          },
          onSubmitted: _search,
          leading: IconButton(
            tooltip: '搜索',
            onPressed: () => _search(text.text),
            icon: const Icon(Icons.search_rounded),
          ),
          trailing: [
            IconButton(
              tooltip: '清空输入',
              onPressed: _clearSearch,
              icon: const Icon(Icons.clear_rounded),
            ),
          ],
        ),
      ),
      if (loading) const LinearProgressIndicator(),
      Expanded(
        child: error != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(error!, textAlign: TextAlign.center),
                      TextButton(
                        onPressed: () => _search(text.text),
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                ),
              )
            : loading
            ? const SizedBox.shrink()
            : results.isEmpty
            ? Center(child: Text(searched ? '没有找到歌曲' : '输入关键词或 B 站投稿编号'))
            : ListView.builder(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.only(bottom: 12),
                itemCount: results.length,
                itemBuilder: (context, index) => SongRow(
                  track: results[index],
                  index: index,
                  showFavoriteCount: true,
                  onActions: () =>
                      showTrackActions(context, widget.model, results[index]),
                  onPlay: () => widget.model.player.playTrack(results[index]),
                  onDetails: () =>
                      openTrack(context, widget.model, results[index]),
                ),
              ),
      ),
    ],
  );
}

IconData modeIcon(PlayMode mode) => switch (mode) {
  PlayMode.sequence => Icons.repeat_rounded,
  PlayMode.shuffle => Icons.shuffle_rounded,
  PlayMode.repeat => Icons.repeat_one_rounded,
};

class Cover extends StatelessWidget {
  const Cover({
    super.key,
    required this.track,
    this.size = 48,
    this.radius = 12,
  });
  final Track? track;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme;
    final url = track?.cover ?? '';
    final placeholder = ColoredBox(
      color: color.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.music_note_rounded,
          color: color.onSurfaceVariant,
          size: size * .42,
        ),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox.square(
        dimension: size,
        child: url.isEmpty
            ? placeholder
            : Image.network(
                url,
                headers: const {'Referer': BiliClient.referer},
                fit: BoxFit.cover,
                cacheWidth: (size * MediaQuery.devicePixelRatioOf(context))
                    .round(),
                errorBuilder: (_, _, _) => placeholder,
                frameBuilder: (_, child, frame, synchronous) =>
                    synchronous || frame != null ? child : placeholder,
              ),
      ),
    );
  }
}

class SongRow extends StatelessWidget {
  const SongRow({
    super.key,
    required this.track,
    required this.index,
    required this.onPlay,
    required this.onDetails,
    required this.onActions,
    this.selected,
    this.onLongPress,
    this.highlighted = false,
    this.showFavoriteCount = false,
  });
  final Track track;
  final int index;
  final VoidCallback onPlay;
  final VoidCallback onDetails;
  final VoidCallback onActions;
  final VoidCallback? onLongPress;
  final bool? selected;
  final bool highlighted;
  final bool showFavoriteCount;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: selected == true
          ? colors.secondaryContainer
          : selected == null && highlighted
          ? colors.secondaryContainer.withValues(alpha: 0.5)
          : Colors.transparent,
      child: Row(
        children: [
          Semantics(
            button: true,
            label: selected == null ? '播放 ${track.title}' : '选择 ${track.title}',
            child: InkWell(
              onTap: onPlay,
              onLongPress: onLongPress,
              child: SizedBox(
                width: 48,
                height: 64,
                child: Center(
                  child: selected == null
                      ? Text(
                          '${index + 1}',
                          style: TextStyle(
                            color: highlighted
                                ? colors.primary
                                : colors.onSurfaceVariant,
                            fontWeight: highlighted ? FontWeight.bold : null,
                          ),
                        )
                      : Icon(
                          selected!
                              ? Icons.check_circle
                              : Icons.radio_button_unchecked,
                        ),
                ),
              ),
            ),
          ),
          Expanded(
            child: InkWell(
              onTap: onDetails,
              onLongPress: onLongPress ?? onActions,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                child: Row(
                  children: [
                    Cover(track: track),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          if (track.author.isNotEmpty)
                            Text(
                              track.author,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: colors.onSurfaceVariant),
                            ),
                          if (showFavoriteCount && track.favoriteCount != null)
                            Text(
                              favoriteCountLabel(track.favoriteCount!),
                              style: Theme.of(context).textTheme.labelSmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                    if (track.seconds > 0)
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: Text(
                          timeLabel(track.seconds),
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (selected == null)
            IconButton(
              onPressed: onActions,
              icon: const Icon(Icons.more_vert_rounded),
              tooltip: '歌曲选项',
            ),
        ],
      ),
    );
  }
}

class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key, required this.model});
  final AppModel model;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model.player.changed,
    builder: (context, _) {
      final player = model.player;
      final track = player.now;
      if (track == null) return const SizedBox.shrink();
      final theme = Theme.of(context);
      return Material(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(24),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => openTrack(context, model, track),
          highlightColor: theme.colorScheme.onSecondaryContainer.withValues(
            alpha: 0.10,
          ),
          splashFactory: NoSplash.splashFactory,
          child: Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 0, 8),
                  child: Row(
                    children: [
                      Cover(track: track, size: 42),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            if (player.error != null)
                              Text(
                                '播放失败，点播放重试',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: theme.colorScheme.error,
                                ),
                              )
                            else if (track.author.isNotEmpty ||
                                player.position > Duration.zero)
                              Text(
                                [
                                  if (!player.playing &&
                                      player.position > Duration.zero)
                                    timeLabel(player.position.inSeconds),
                                  if (track.author.isNotEmpty) track.author,
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelMedium,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: '上一首',
                onPressed: player.skipToPrevious,
                icon: const Icon(Icons.skip_previous_rounded),
              ),
              IconButton(
                tooltip: player.playing ? '暂停' : '播放',
                onPressed: player.toggle,
                icon: Icon(
                  player.playing
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                ),
              ),
              IconButton(
                tooltip: '下一首',
                onPressed: player.skipToNext,
                icon: const Icon(Icons.skip_next_rounded),
              ),
              const SizedBox(width: 4),
            ],
          ),
        ),
      );
    },
  );
}

Future<void> launchOriginal(Track track) async {
  if (track.isLocal) return;
  final video = track.video;
  if (video.isEmpty) return;
  await launchUrl(
    Uri.https('www.bilibili.com', '/video/$video'),
    mode: LaunchMode.externalApplication,
  );
}
