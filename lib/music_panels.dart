import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'bili_client.dart';
import 'lyrics.dart';
import 'music_library.dart';
import 'music_player.dart';
import 'music_screens.dart';
import 'roam_preferences.dart';
import 'track.dart';

Future<void> showTrackActions(
  BuildContext context,
  AppModel model,
  Track track, {
  Future<void> Function()? onRemove,
}) async {
  final selected = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    builder: (sheet) => SingleChildScrollView(
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Cover(track: track),
              title: Text(track.title),
              subtitle: Text(track.author),
              dense: true,
            ),
            for (final (id, icon, label) in [
              (
                'favorite',
                Icons.favorite_border_rounded,
                model.library.isFavorite(track) ? '取消收藏' : '收藏歌曲',
              ),
              ('next', Icons.queue_play_next_rounded, '下一首播放'),
              ('playlist', Icons.playlist_add_rounded, '加入歌单'),
              if (!track.isLocal) ...[
                ('roam', Icons.explore_outlined, '从这首歌开始漫游'),
                ('parts', Icons.segment_rounded, '查看分 P'),
                ('download', Icons.download_outlined, '缓存到本机'),
                ('original', Icons.open_in_new_rounded, '打开原投稿'),
              ],
              if (onRemove != null)
                ('remove', Icons.delete_outline_rounded, '移除这首歌'),
            ])
              ListTile(
                leading: Icon(icon),
                title: Text(label),
                onTap: () => Navigator.pop(sheet, id),
              ),
          ],
        ),
      ),
    ),
  );
  if (!context.mounted || selected == null) return;
  try {
    switch (selected) {
      case 'favorite':
        final resolved = track.part.isEmpty && !track.isLocal
            ? await model.api.resolve(track)
            : track;
        await model.library.toggleFavorite(resolved);
      case 'next':
        model.player.enqueue(track, next: true);
        message(context, '已加入下一首');
      case 'playlist':
        await addTracksToPlaylist(context, model, [track]);
      case 'roam':
        await model.player.startRoaming(track);
      case 'parts':
        await _showParts(context, model, track);
      case 'download':
        message(context, '正在缓存');
        await model.player.download(track);
        if (context.mounted) message(context, '已缓存');
      case 'original':
        await launchOriginal(track);
      case 'remove':
        await onRemove?.call();
    }
  } catch (failure) {
    if (context.mounted) message(context, failure.toString());
  }
}

Future<bool> addTracksToPlaylist(
  BuildContext context,
  AppModel model,
  List<Track> tracks, {
  String? ignoreId,
  bool fromFavorites = false,
  bool move = false,
}) async {
  final list = model.library.data.playlists.where(
    (playlist) => playlist.id != ignoreId,
  );
  if (move && fromFavorites && list.isEmpty) {
    message(context, '请先创建一个目标歌单');
    return false;
  }
  final target = await showModalBottomSheet<({String? id, String name})>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    builder: (sheet) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          if (move)
            const ListTile(
              title: Text('批量转移'),
              subtitle: Text('选择目标歌单，所选歌曲将从当前歌单移出'),
            )
          else
            ListTile(
              leading: const Icon(Icons.playlist_add_rounded),
              title: const Text('新建歌单'),
              onTap: () => Navigator.pop(sheet, (id: '', name: '')),
            ),
          if (!fromFavorites)
            ListTile(
              leading: const Icon(Icons.favorite_border_rounded),
              title: const Text('我喜欢的音乐'),
              onTap: () => Navigator.pop(sheet, (id: null, name: '我喜欢的音乐')),
            ),
          for (final playlist in list)
            ListTile(
              leading: const Icon(Icons.queue_music_rounded),
              title: Text(playlist.name),
              onTap: () =>
                  Navigator.pop(sheet, (id: playlist.id, name: playlist.name)),
            ),
        ],
      ),
    ),
  );
  if (target == null || !context.mounted) return false;
  if (target.id == '') {
    final name = await textPrompt(context, '新建歌单', '歌单名称');
    if (name == null) return false;
    await model.library.addPlaylist(name, tracks: tracks);
    return true;
  }
  try {
    final count = await model.library.fileTracks(
      tracks,
      targetId: target.id,
      sourceId: ignoreId,
      move: move,
    );
    if (move && context.mounted) {
      message(
        context,
        count > 0 ? '已转移 $count 首到「${target.name}」' : '没有可转移的歌曲',
      );
    }
    return count > 0;
  } catch (error) {
    if (context.mounted) message(context, '无法保存歌单：$error');
    return false;
  }
}

Future<void> _showParts(
  BuildContext context,
  AppModel model,
  Track track,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (sheet) => SizedBox(
      height: MediaQuery.sizeOf(sheet).height * .68,
      child: _AsyncList<List<Track>>(
        fetch: () => model.api.pages(track.video),
        buildRows: (tracks) => ListView.builder(
          itemCount: tracks.length,
          itemBuilder: (context, index) => ListTile(
            title: Text(tracks[index].title),
            leading: Text('${index + 1}'),
            trailing: Text(timeLabel(tracks[index].seconds)),
            onTap: () {
              Navigator.pop(sheet);
              unawaited(model.player.playList(tracks, start: index));
            },
          ),
        ),
      ),
    ),
  );
}

Future<void> _hideSong(
  BuildContext context,
  AppModel model,
  Track track,
) async {
  final result = model.player.dislikeCurrent();
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: const Text('漫游将不再推荐这条投稿'),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () async {
            await model.library.roam.unhide(track);
          },
        ),
      ),
    );
  try {
    await result;
  } catch (_) {
    if (context.mounted) message(context, '无法保存漫游反馈');
  }
}

Future<void> showRoamOptions(BuildContext context, AppModel model) {
  final prefs = model.library.roam;
  final player = model.player;
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: ListenableBuilder(
        listenable: player.changed,
        builder: (context, _) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('漫游偏好', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 16),
              SegmentedButton<RoamStyle>(
                showSelectedIcon: false,
                segments: [
                  for (final s in RoamStyle.values)
                    ButtonSegment(value: s, label: Text(s.label)),
                ],
                selected: {prefs.style},
                onSelectionChanged: (values) async {
                  try {
                    await player.changeRoamStyle(values.single);
                  } catch (_) {
                    if (sheet.mounted) message(sheet, '漫游偏好保存失败');
                  }
                },
              ),
              const SizedBox(height: 12),
              Text(prefs.style.description),
              const SizedBox(height: 8),
              Text(
                '结合收藏、歌单和听歌历史选歌，避开最近听过的投稿。快速跳过会降低相同作者的推荐频率。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (player.roaming) ...[
                const SizedBox(height: 16),
                FilledButton.tonalIcon(
                  onPressed: player.findingMusic
                      ? null
                      : () async {
                          await player.refreshRoam();
                          if (sheet.mounted && player.roamNotice == null) {
                            Navigator.pop(sheet);
                          }
                        },
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(player.findingMusic ? '正在选歌…' : '换一批'),
                ),
                if (player.roamNotice != null)
                  Text(player.roamNotice!, textAlign: TextAlign.center),
                TextButton(
                  onPressed: () {
                    player.setRoaming(false);
                    Navigator.pop(sheet);
                  },
                  child: const Text('结束漫游，保留队列'),
                ),
              ],
              if (prefs.hiddenCount + prefs.skipCount > 0) ...[
                const Divider(),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('清除漫游反馈'),
                  subtitle: Text(
                    '不感兴趣 ${prefs.hiddenCount} 条 · 快速跳过 ${prefs.skipCount} 条',
                  ),
                  trailing: const Icon(Icons.restart_alt),
                  onTap: () async {
                    final yes = await showDialog<bool>(
                      context: context,
                      builder: (dialog) => AlertDialog(
                        title: const Text('清除漫游反馈？'),
                        content: const Text(
                          '之前跳过或标记不感兴趣的歌曲将有机会再次被推荐。收藏和历史不受影响。',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(dialog),
                            child: const Text('取消'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(dialog, true),
                            child: const Text('清除'),
                          ),
                        ],
                      ),
                    );
                    if (yes != true || !sheet.mounted) return;
                    await player.clearRoamFeedback();
                    if (sheet.mounted) Navigator.pop(sheet);
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

class NowPlaying extends StatefulWidget {
  const NowPlaying({super.key, required this.model});
  final AppModel model;
  @override
  State<NowPlaying> createState() => _NowPlayingState();
}

class _NowPlayingState extends State<NowPlaying> {
  AppModel get model => widget.model;
  MusicPlayer get player => model.player;
  String lastArt = '';
  ColorScheme? artColors;
  Brightness? lastBrightness;

  void extract(Track? track, Brightness brightness) {
    final art = track?.cover ?? '';
    if (lastArt == art && lastBrightness == brightness) return;
    lastArt = art;
    lastBrightness = brightness;
    artColors = null;
    if (art.isEmpty) return;
    unawaited(
      ColorScheme.fromImageProvider(
        provider: ResizeImage(
          NetworkImage(art, headers: const {'Referer': BiliClient.referer}),
          width: 128,
        ),
        brightness: brightness,
      ).then((colors) {
        if (mounted && lastArt == art && lastBrightness == brightness) {
          setState(() => artColors = colors);
        }
      }, onError: (Object _) {}),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([player.changed, model.library]),
    builder: (context, _) {
      final track = player.now;
      final parent = Theme.of(context);
      extract(track, parent.brightness);
      final colors = artColors ?? parent.colorScheme;
      return Theme(
        data: parent.copyWith(
          colorScheme: colors,
          scaffoldBackgroundColor: colors.surface,
        ),
        child: Builder(
          builder: (context) {
            return Scaffold(
              appBar: AppBar(
                backgroundColor: colors.surface,
                title: Text(
                  player.roaming ? '音乐漫游' : '正在播放',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                actions: [
                  IconButton(
                    tooltip: '播放队列',
                    onPressed: () => _showQueue(context, model),
                    icon: const Icon(Icons.queue_music_rounded),
                  ),
                ],
              ),
              body: SafeArea(
                top: false,
                child: LayoutBuilder(
                  builder: (context, bounds) {
                    final side = bounds.maxWidth < 352 ? 12.0 : 24.0;
                    final wide = bounds.maxWidth >= wideLayoutWidth;
                    final width = math.min(
                      bounds.maxWidth - side * 2,
                      wide ? 980.0 : 560.0,
                    );
                    final artSize = math.max(
                      1.0,
                      math.min(
                        wide ? (width - 28) * .4 : width,
                        wide ? bounds.maxHeight - 32 : bounds.maxHeight * .47,
                      ),
                    );
                    final cover = Center(
                      child: Cover(track: track, size: artSize, radius: 28),
                    );
                    final controls = Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    track?.title ?? '没有歌曲',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .headlineSmall
                                        ?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    track?.author ?? '',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                  if (track != null && !track.isLocal)
                                    _FavoriteCount(
                                      key: ValueKey(track.video),
                                      track: track,
                                      api: model.api,
                                    ),
                                ],
                              ),
                            ),
                            if (track != null)
                              IconButton.filledTonal(
                                tooltip: model.library.isFavorite(track)
                                    ? '取消收藏'
                                    : '收藏',
                                onPressed: () => model.library.toggleFavorite(
                                  player.now ?? track,
                                ),
                                icon: Icon(
                                  model.library.isFavorite(track)
                                      ? Icons.favorite
                                      : Icons.favorite_border_rounded,
                                ),
                              ),
                            if (track != null)
                              IconButton(
                                tooltip: '歌曲选项',
                                onPressed: () =>
                                    showTrackActions(context, model, track),
                                icon: const Icon(Icons.more_vert_rounded),
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        if (player.loading) const LinearProgressIndicator(),
                        if (player.error case final failure?)
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  failure,
                                  style: TextStyle(color: colors.error),
                                ),
                              ),
                              TextButton(
                                onPressed: player.play,
                                child: const Text('重试'),
                              ),
                            ],
                          ),
                        if (player.roaming && player.roamNotice != null)
                          Text(
                            player.roamNotice!,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        _Progress(player: player),
                        const SizedBox(height: 8),
                        Wrap(
                          alignment: WrapAlignment.spaceEvenly,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          runSpacing: 6,
                          children: [
                            IconButton(
                              tooltip: player.mode.label,
                              onPressed: () => player.changeMode(
                                PlayMode.values[(player.mode.index + 1) %
                                    PlayMode.values.length],
                              ),
                              icon: Icon(modeIcon(player.mode)),
                            ),
                            IconButton(
                              tooltip: '上一首',
                              iconSize: 32,
                              onPressed: player.skipToPrevious,
                              icon: const Icon(Icons.skip_previous_rounded),
                            ),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(76, 64),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    player.playing ? 18 : 34,
                                  ),
                                ),
                              ),
                              onPressed: player.toggle,
                              child: Icon(
                                player.playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: 34,
                                semanticLabel: player.playing ? '暂停' : '播放',
                              ),
                            ),
                            IconButton(
                              tooltip: '下一首',
                              iconSize: 32,
                              onPressed: player.skipToNext,
                              icon: const Icon(Icons.skip_next_rounded),
                            ),
                            IconButton(
                              tooltip: '播放队列',
                              onPressed: () => _showQueue(context, model),
                              icon: const Icon(Icons.queue_music_rounded),
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 10,
                          runSpacing: 6,
                          children: [
                            if (player.roaming) ...[
                              ActionChip(
                                avatar: const Icon(Icons.tune_rounded),
                                label: Text(model.library.roam.style.label),
                                onPressed: () =>
                                    showRoamOptions(context, model),
                              ),
                              ActionChip(
                                avatar: const Icon(Icons.refresh_rounded),
                                label: Text(
                                  player.findingMusic ? '选歌中' : '换一批',
                                ),
                                onPressed: player.findingMusic
                                    ? null
                                    : player.refreshRoam,
                              ),
                              if (track != null && !track.isLocal)
                                ActionChip(
                                  avatar: const Icon(Icons.thumb_down_outlined),
                                  label: const Text('不感兴趣'),
                                  onPressed: () =>
                                      _hideSong(context, model, track),
                                ),
                            ],
                            ActionChip(
                              avatar: const Icon(Icons.timer_outlined),
                              label: Text(
                                player.sleepUntil == null ? '定时' : '定时已开',
                              ),
                              onPressed: () => _showSleep(context, player),
                            ),
                            if (track != null && !track.isLocal)
                              ActionChip(
                                avatar: const Icon(Icons.lyrics_outlined),
                                label: const Text('歌词'),
                                onPressed: () =>
                                    _showLyrics(context, model, track),
                              ),
                          ],
                        ),
                      ],
                    );
                    return SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(side, 12, side, 22),
                      child: Center(
                        child: SizedBox(
                          width: width,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (wide)
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    SizedBox(width: width * .4, child: cover),
                                    const SizedBox(width: 28),
                                    Expanded(child: controls),
                                  ],
                                )
                              else
                                Column(
                                  children: [
                                    cover,
                                    const SizedBox(height: 20),
                                    controls,
                                  ],
                                ),
                              if (track != null && !track.isLocal) ...[
                                const SizedBox(height: 24),
                                _CommentPreview(
                                  key: ValueKey(track.video),
                                  track: track,
                                  api: model.api,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            );
          },
        ),
      );
    },
  );
}

class _FavoriteCount extends StatefulWidget {
  const _FavoriteCount({super.key, required this.track, required this.api});
  final Track track;
  final BiliClient api;

  @override
  State<_FavoriteCount> createState() => _FavoriteCountState();
}

class _FavoriteCountState extends State<_FavoriteCount> {
  late final request = widget.api.favoriteCount(widget.track.video);

  @override
  Widget build(BuildContext context) {
    Widget label(int count) => Text(
      favoriteCountLabel(count),
      style: Theme.of(context).textTheme.labelMedium,
    );
    if (widget.track.favoriteCount case final count?) return label(count);
    return FutureBuilder<int?>(
      future: request,
      builder: (_, state) {
        final count = state.data;
        return count == null ? const SizedBox.shrink() : label(count);
      },
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.player});
  final MusicPlayer player;
  @override
  Widget build(BuildContext context) => StreamBuilder<Duration>(
    stream: player.positions,
    initialData: player.position,
    builder: (context, snapshot) {
      final length = player.length.inMilliseconds;
      final position = (player.position.inMilliseconds).clamp(
        0,
        length < 1 ? 1 : length,
      );
      return Column(
        children: [
          Slider(
            value: position.toDouble(),
            max: length < 1 ? 1 : length.toDouble(),
            onChanged: length > 0 && !player.loading
                ? (value) => player.seek(Duration(milliseconds: value.round()))
                : null,
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(timeLabel(position ~/ 1000)),
              if (player.actualQuality != 0)
                Text(qualityLabel(player.actualQuality)),
              Text(timeLabel(length ~/ 1000)),
            ],
          ),
        ],
      );
    },
  );
}

String qualityLabel(int value) => switch (value) {
  30280 => '高音质',
  30232 => '标准音质',
  30216 => '省流音质',
  _ => '音质 $value',
};

Future<void> _showQueue(BuildContext context, AppModel model) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheet) => SizedBox(
        height: MediaQuery.sizeOf(sheet).height * .7,
        child: ListenableBuilder(
          listenable: model.player.changed,
          builder: (context, _) {
            final tracks = model.player.items;
            return Column(
              children: [
                ListTile(
                  title: const Text('播放队列'),
                  trailing: Text('${tracks.length} 首'),
                ),
                Expanded(
                  child: ReorderableListView.builder(
                    itemCount: tracks.length,
                    onReorderItem: model.player.moveQueueItem,
                    itemBuilder: (context, index) {
                      final track = tracks[index];
                      return ListTile(
                        key: ValueKey('${track.key}-$index'),
                        title: Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        leading: Cover(track: track, size: 42),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: '从队列移除',
                              onPressed: () =>
                                  model.player.removeFromQueue(index),
                              icon: const Icon(Icons.remove_circle_outline),
                            ),
                            ReorderableDragStartListener(
                              index: index,
                              child: const Icon(Icons.drag_handle),
                            ),
                          ],
                        ),
                        selected: model.player.now?.matches(track) == true,
                        onTap: () => model.player.skipToQueueItem(index),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );

Future<void> _showSleep(BuildContext context, MusicPlayer player) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('定时关闭')),
            for (final minutes in [15, 30, 45, 60])
              ListTile(
                title: Text('$minutes 分钟后暂停'),
                onTap: () {
                  player.setSleepTimer(Duration(minutes: minutes));
                  Navigator.pop(sheet);
                },
              ),
            if (player.sleepUntil != null)
              ListTile(
                title: const Text('取消定时'),
                onTap: () {
                  player.setSleepTimer(null);
                  Navigator.pop(sheet);
                },
              ),
          ],
        ),
      ),
    );

class _CommentPreview extends StatelessWidget {
  const _CommentPreview({super.key, required this.track, required this.api});
  final Track track;
  final BiliClient api;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('B 站评论', style: Theme.of(context).textTheme.titleMedium),
      _AsyncList<CommentBatch>(
        fetch: () => api.comments(track),
        buildRows: (page) {
          final preview = page.rows.where((row) => row.body.trim().isNotEmpty);
          if (preview.isEmpty && page.next.isEmpty) {
            return const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text('暂无评论'),
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final row in preview.take(2))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    row.user,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    row.body,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => _showComments(context, api, track, page),
                  child: const Text('查看全部评论'),
                ),
              ),
            ],
          );
        },
      ),
    ],
  );
}

Future<void> _showComments(
  BuildContext context,
  BiliClient api,
  Track track,
  CommentBatch firstPage,
) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (sheet) => SizedBox(
    height: MediaQuery.sizeOf(sheet).height * .72,
    child: _Comments(api: api, track: track, firstPage: firstPage),
  ),
);

class _Comments extends StatefulWidget {
  const _Comments({
    required this.api,
    required this.track,
    required this.firstPage,
  });
  final BiliClient api;
  final Track track;
  final CommentBatch firstPage;
  @override
  State<_Comments> createState() => _CommentsState();
}

class _CommentsState extends State<_Comments> {
  final rows = <String, BiliComment>{};
  final loadedOffsets = <String>{};
  String offset = '';
  String? error;
  bool loading = false;

  @override
  void initState() {
    super.initState();
    _append(widget.firstPage);
  }

  void _append(CommentBatch batch) {
    for (final item in batch.rows) {
      if (item.id.isNotEmpty && item.body.isNotEmpty) rows[item.id] = item;
    }
    loadedOffsets.add(offset);
    offset = loadedOffsets.contains(batch.next) ? '' : batch.next;
  }

  Future<void> _load() async {
    if (loading) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final batch = await widget.api.comments(widget.track, offset: offset);
      if (!mounted) return;
      setState(() => _append(batch));
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final comments = rows.values.toList();
    return Column(
      children: [
        ListTile(
          title: const Text('B 站评论'),
          subtitle: Text(
            widget.track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: IconButton(
            tooltip: '关闭评论',
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close_rounded),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.separated(
            itemCount: comments.length + 1,
            separatorBuilder: (_, _) =>
                const Divider(height: 1, indent: 20, endIndent: 20),
            itemBuilder: (context, index) {
              if (index == comments.length) {
                if (loading) {
                  return const Padding(
                    padding: EdgeInsets.all(20),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                if (error != null) {
                  return Column(
                    children: [
                      Text(error!),
                      TextButton(onPressed: _load, child: const Text('重试')),
                    ],
                  );
                }
                if (offset.isNotEmpty) {
                  return TextButton(
                    onPressed: _load,
                    child: const Text('加载更多评论'),
                  );
                }
                if (comments.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: Text('暂无评论')),
                  );
                }
                return const SizedBox(height: 16);
              }
              final row = comments[index];
              final date = DateTime.fromMillisecondsSinceEpoch(
                row.epochSeconds * 1000,
              );
              final style = Theme.of(context).textTheme;
              return Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            row.user,
                            style: style.titleSmall,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (row.epochSeconds > 0)
                          Text(
                            MaterialLocalizations.of(context)
                                .formatShortDate(date),
                            style: style.labelSmall,
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    SelectableText(row.body),
                    if (row.likes > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: Text('赞 ${row.likes}', style: style.labelMedium),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

Future<void> _showLyrics(BuildContext context, AppModel model, Track track) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheet) => SizedBox(
        height: MediaQuery.sizeOf(sheet).height * .7,
        child: Column(
          children: [
            ListTile(title: const Text('歌词'), subtitle: Text(track.title)),
            Expanded(
              child: _AsyncList<TrackLyrics>(
                fetch: () => TrackLyrics.fetch(track, model.api),
                buildRows: (lyrics) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (lyrics.source.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: Text(
                            lyrics.source,
                            style: Theme.of(sheet).textTheme.labelSmall,
                          ),
                        ),
                      Expanded(
                        child: lyrics.timed.isNotEmpty
                            ? _TimedLyrics(model.player, lyrics.timed)
                            : SingleChildScrollView(
                                padding: const EdgeInsets.all(20),
                                child: Text(
                                  lyrics.plain.isEmpty
                                      ? '暂无匹配的歌词'
                                      : lyrics.plain,
                                ),
                              ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );

class _TimedLyrics extends StatefulWidget {
  const _TimedLyrics(this.player, this.lines);
  final MusicPlayer player;
  final List<LyricLine> lines;
  @override
  State<_TimedLyrics> createState() => _TimedLyricsState();
}

class _TimedLyricsState extends State<_TimedLyrics> {
  final controller = ScrollController();
  int current = 0;
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<Duration>(
    stream: widget.player.positions,
    initialData: widget.player.position,
    builder: (context, snapshot) {
      final position = widget.player.position;
      final index = widget.lines
          .lastIndexWhere((row) => row.start <= position)
          .clamp(0, widget.lines.length - 1);
      if (index != current) {
        current = index;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !controller.hasClients) return;
          final desired = (index * 64 - 95)
              .clamp(0.0, controller.position.maxScrollExtent)
              .toDouble();
          unawaited(
            controller.animateTo(
              desired,
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOut,
            ),
          );
        });
      }
      return ListView.builder(
        controller: controller,
        itemExtent: 64,
        itemCount: widget.lines.length,
        itemBuilder: (context, i) => ListTile(
          selected: i == index,
          title: Text(
            widget.lines[i].text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => widget.player.seek(widget.lines[i].start),
        ),
      );
    },
  );
}

class _AsyncList<T> extends StatefulWidget {
  const _AsyncList({required this.fetch, required this.buildRows});
  final Future<T> Function() fetch;
  final Widget Function(T) buildRows;
  @override
  State<_AsyncList<T>> createState() => _AsyncListState<T>();
}

class _AsyncListState<T> extends State<_AsyncList<T>> {
  late Future<T> request = widget.fetch();
  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
    future: request,
    builder: (context, state) {
      if (state.hasError) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(state.error.toString()),
              ),
              TextButton(
                onPressed: () => setState(() => request = widget.fetch()),
                child: const Text('重试'),
              ),
            ],
          ),
        );
      }
      if (!state.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      return widget.buildRows(state.requireData);
    },
  );
}

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.model});
  final AppModel model;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([model, model.player.changed]),
    builder: (context, _) => ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        const _Group('账号'),
        ListTile(
          leading: _BiliAvatar(profile: model.biliProfile, size: 42),
          title: Text(
            model.biliProfile?.name.isNotEmpty == true
                ? model.biliProfile!.name
                : model.api.sessionCookie.isEmpty
                ? '登录 B 站'
                : 'B 站账号',
          ),
          subtitle: Text(
            model.api.sessionCookie.isEmpty ? '用哔哩哔哩客户端扫码' : '查看账号或退出登录',
          ),
          onTap: () => Navigator.of(context).push<void>(
            MaterialPageRoute(builder: (_) => BiliLoginScreen(model: model)),
          ),
        ),
        const _Group('外观与播放'),
        ListTile(
          leading: const Icon(Icons.palette_outlined),
          title: const Text('主题配色'),
          subtitle: Text(model.palette.label),
          trailing: CircleAvatar(
            radius: 11,
            backgroundColor: model.palette.seed,
          ),
          onTap: () => _pickPalette(context),
        ),
        SwitchListTile(
          value: model.themeMode == ThemeMode.dark,
          onChanged: model.changeBrightness,
          secondary: const Icon(Icons.dark_mode_outlined),
          title: const Text('深色模式'),
        ),
        ListTile(
          leading: const Icon(Icons.graphic_eq_rounded),
          title: const Text('音质'),
          trailing: DropdownButton<int>(
            value: model.player.quality,
            onChanged: (value) {
              if (value != null) model.player.changeQuality(value);
            },
            items: [30280, 30232, 30216]
                .map(
                  (value) => DropdownMenuItem(
                    value: value,
                    child: Text(qualityLabel(value)),
                  ),
                )
                .toList(),
          ),
        ),
        SwitchListTile(
          value: model.player.roaming,
          onChanged: model.player.setRoaming,
          secondary: const Icon(Icons.explore_outlined),
          title: const Text('相关歌曲漫游'),
          subtitle: const Text('接近队列末尾时补充相关投稿'),
        ),
        ListTile(
          leading: const Icon(Icons.tune_rounded),
          title: const Text('漫游偏好'),
          subtitle: Text('${model.library.roam.style.label} · 调整推荐和管理反馈'),
          onTap: () => showRoamOptions(context, model),
        ),
        const _Group('数据'),
        ListTile(
          leading: const Icon(Icons.upload_file_rounded),
          title: const Text('导出音乐库'),
          onTap: () async {
            try {
              await model.player.saveProgress();
              final saved = await platform.invokeMethod<bool>(
                'exportLibrary',
                model.library.data.encode(),
              );
              if (context.mounted && saved == true) message(context, '备份已保存');
            } catch (error) {
              if (context.mounted) message(context, error.toString());
            }
          },
        ),
        ListTile(
          leading: const Icon(Icons.file_open_rounded),
          title: const Text('导入音乐库'),
          subtitle: const Text('支持本应用和旧版 JSON 备份，默认合并'),
          onTap: () => _import(context),
        ),
        const ListTile(
          leading: Icon(Icons.widgets_outlined),
          title: Text('4×2 桌面组件'),
          subtitle: Text('在桌面长按空白处，添加「Music」组件。'),
        ),
      ],
    ),
  );

  Future<void> _pickPalette(BuildContext context) async {
    final choice = await showModalBottomSheet<MusicPalette>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: RadioGroup<MusicPalette>(
            groupValue: model.palette,
            onChanged: (value) => Navigator.pop(sheet, value),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const ListTile(title: Text('主题配色')),
                for (final item in MusicPalette.values)
                  RadioListTile<MusicPalette>(
                    value: item,
                    title: Text(item.label),
                    secondary: CircleAvatar(
                      radius: 12,
                      backgroundColor: item.seed,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (choice != null) await model.changePalette(choice);
  }

  Future<void> _import(BuildContext context) async {
    try {
      final input = await platform.invokeMethod<String>('importLibrary');
      if (input == null || !context.mounted) return;
      final backup = input.length > 65536
          ? await compute(LibraryData.decode, input)
          : LibraryData.decode(input);
      if (!context.mounted) return;
      var merge = true;
      final choice = await showDialog<bool>(
        context: context,
        builder: (dialog) => StatefulBuilder(
          builder: (context, change) => AlertDialog(
            scrollable: true,
            title: const Text('导入预览'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '备份包含 ${backup.favorites.length} 首收藏、${backup.playlists.length} 个歌单、${backup.history.length} 条历史和 ${backup.queue.length} 首队列歌曲。',
                ),
                const SizedBox(height: 16),
                if (backup.canReplace)
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: true, label: Text('合并')),
                      ButtonSegment(value: false, label: Text('覆盖')),
                    ],
                    selected: {merge},
                    onSelectionChanged: (v) => change(() => merge = v.single),
                  )
                else
                  const Text('这份旧备份缺少部分列表，只能合并。'),
                const SizedBox(height: 12),
                Text(
                  merge
                      ? '补充收藏、歌单和历史，重复歌曲只添加一次。保留本机队列和续播进度。'
                      : '将停止播放，替换本机收藏、歌单、历史、队列和续播进度。空列表也会覆盖原内容。',
                  style: merge
                      ? null
                      : TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, merge),
                child: Text(merge ? '导入' : '确认覆盖'),
              ),
            ],
          ),
        ),
      );
      if (choice == null || !context.mounted) return;
      if (choice) {
        await model.library.import(backup, merge: true);
      } else {
        await model.player.stop();
        try {
          await model.library.import(backup);
        } finally {
          model.player.restoreQueue();
        }
      }
      if (context.mounted) message(context, choice ? '音乐库已合并' : '音乐库已恢复');
    } on FormatException catch (error) {
      if (context.mounted) message(context, '无法导入：${error.message}');
    } catch (error) {
      if (context.mounted) message(context, '无法导入音乐库，请检查文件与可用空间');
    }
  }
}

class _Group extends StatelessWidget {
  const _Group(this.title);
  final String title;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 18, 16, 4),
    child: Text(
      title,
      style: TextStyle(
        color: Theme.of(context).colorScheme.primary,
        fontWeight: FontWeight.bold,
      ),
    ),
  );
}

class _BiliAvatar extends StatelessWidget {
  const _BiliAvatar({this.profile, required this.size});
  final BiliProfile? profile;
  final double size;

  @override
  Widget build(BuildContext context) {
    final avatar = Uri.tryParse(profile?.avatar ?? '');
    final placeholder = Icon(Icons.account_circle_outlined, size: size);
    if (avatar == null || avatar.scheme != 'https' || avatar.host.isEmpty) {
      return placeholder;
    }
    return ClipOval(
      child: Image.network(
        avatar.toString(),
        width: size,
        height: size,
        fit: BoxFit.cover,
        headers: const {'Referer': BiliClient.referer},
        errorBuilder: (_, _, _) => placeholder,
      ),
    );
  }
}

class BiliLoginScreen extends StatefulWidget {
  const BiliLoginScreen({
    super.key,
    required this.model,
    this.closeAfterLogin = false,
  });
  final AppModel model;
  final bool closeAfterLogin;
  @override
  State<BiliLoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<BiliLoginScreen> {
  Timer? timer;
  String address = '';
  String hint = '正在获取二维码…';
  BiliProfile? account;
  int generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    final request = ++generation;
    timer?.cancel();
    setState(() {
      address = '';
      hint = '正在连接 B 站…';
    });
    try {
      if (widget.model.api.sessionCookie.isNotEmpty) {
        final profile = await widget.model.refreshBiliProfile();
        if (!mounted || generation != request) return;
        if (profile != null) {
          setState(() => account = profile);
          return;
        }
        await widget.model.storeSession('');
      }
      final code = await widget.model.api.createLogin();
      if (!mounted || generation != request) return;
      setState(() {
        address = code.address;
        hint = '请使用哔哩哔哩客户端扫码';
      });
      _schedule(code.key, request);
    } catch (error) {
      if (mounted && generation == request) {
        setState(() => hint = error.toString());
      }
    }
  }

  void _schedule(String key, int request) {
    timer = Timer(const Duration(seconds: 2), () async {
      if (!mounted || generation != request) return;
      try {
        final result = await widget.model.api.pollLogin(key);
        if (!mounted || generation != request) return;
        switch (result.code) {
          case 0:
            await widget.model.storeSession(result.cookie);
            if (!mounted || generation != request) return;
            if (widget.closeAfterLogin) {
              unawaited(
                widget.model.refreshBiliProfile().then<void>(
                  (_) {},
                  onError: (Object _) {},
                ),
              );
              Navigator.pop(context);
            } else {
              unawaited(_start());
            }
          case 86038:
            setState(() {
              address = '';
              hint = '二维码已过期，请刷新';
            });
          default:
            if (result.code == 86090) setState(() => hint = '已扫码，请在 B 站确认');
            _schedule(key, request);
        }
      } catch (error) {
        if (mounted && generation == request) {
          setState(() => hint = error.toString());
        }
      }
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('B 站账号')),
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (account != null) ...[
                _BiliAvatar(profile: account, size: 76),
                const SizedBox(height: 12),
                Text(
                  account!.name.isEmpty ? 'B 站账号' : account!.name,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                TextButton(
                  onPressed: () async {
                    await widget.model.storeSession('');
                    if (mounted) {
                      setState(() => account = null);
                      unawaited(_start());
                    }
                  },
                  child: const Text('退出登录'),
                ),
              ] else ...[
                if (address.isNotEmpty)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: QrImageView(data: address, size: 230),
                  ),
                const SizedBox(height: 14),
                Text(hint, textAlign: TextAlign.center),
                TextButton(onPressed: _start, child: const Text('刷新二维码')),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}
