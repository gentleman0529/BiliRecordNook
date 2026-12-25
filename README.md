# 哔哩唱片角

在 Android 上把 B 站投稿当作音乐来听。可以同步收藏夹、整理本地歌单，也可以从一首喜欢的歌开始漫游。

## [下载最新版 APK · Android ARM64](https://github.com/gentleman0529/BiliRecordNook/releases/latest/download/BiliRecordNook-arm64.apk)

适用于 **Android 7.0 及以上的 64 位 ARM 设备**。下载后在手机上打开 APK 即可安装。已安装同签名旧版的用户可以直接覆盖更新。

[更新说明与文件校验](https://github.com/gentleman0529/BiliRecordNook/releases/latest) · [所有版本](https://github.com/gentleman0529/BiliRecordNook/releases)

如果直链无法下载，在发布页展开 **Assets**，选择 **BiliRecordNook-arm64.apk**。GitHub 自动生成的 Source code 压缩包供开发者使用。

## 开始听歌

- **搜索**　输入关键词、BV 号或 AV 号。点歌曲左侧序号直接播放，点右侧打开详情，查看收藏数、评论、歌词和分 P。
- **同步收藏**　打开「音乐库 → B 站同步」，扫码登录后选择收藏夹。首次导入会建立本地歌单，后续同步会补入新投稿并保留本地歌曲。也可以用链接一次性导入。
- **播放歌单**　支持列表循环、单曲循环和加权随机。普通歌单和「我喜欢的音乐」之间可以批量转移歌曲。播放时切换模式，从下一首生效。
- **漫游**　点击音乐库顶部的漫游卡片进入详情，点右侧播放键可留在音乐库。回到收藏或歌单点歌，会退出漫游并按当前列表继续播放。
- **离线收听**　在「离线缓存」右上角菜单扫描本地音频、拖动排序或批量删除。扫描导入的音频只移除列表记录，应用下载的缓存会删除对应文件。

## 桌面组件

在安卓桌面的小组件列表中添加 **Music 4×2**。空闲时可搜索、开始漫游，或打开「我喜欢的音乐」和「最近播放」。没有可用于漫游的在线歌曲时，点漫游会进入搜索。播放时唱片会转动，可以切歌、暂停或切换播放模式。暂停时保留当前封面。

<img src="docs/widget-preview.png" width="388" alt="Music 4×2 桌面组件空闲状态示意图">

## 更多功能

- 播放页随封面取色，支持定时暂停和打开原投稿。歌词优先使用投稿字幕，再尝试匹配 LRCLIB。
- 可导出本地音乐库，在设置中选择五种主题配色和深浅模式。窄屏使用底部导航，宽屏使用侧边导航。

## 构建和验证

开发版本使用 Flutter 3.47.5、Dart 3.13.4、JDK 17 和 Flutter 对应的 Android SDK。

```text
flutter pub get
dart analyze --fatal-infos
flutter test
flutter build apk --release
```

生成的 APK 位于 `build/app/outputs/flutter-apk/`。本地构建使用 Android 调试签名。发布 APK 时可配置自己的发行签名。

## 许可

项目源码采用 [AGPL-3.0](LICENSE) 许可。依赖由各自的许可证约束，B 站投稿和歌词的权利归各自权利人。

搜索、播放、评论和歌词依赖对应网络服务，可用性会随投稿、账号和网络状况变化。
