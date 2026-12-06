import 'package:flutter/foundation.dart';

import '../../data/models/play_task.dart';
import 'player_sheets.dart' show PlayerQueueSnapshot;

/// 一条可选音轨。
///
/// 刻意不直接暴露 media_kit 的 `AudioTrack`：控制层只需要「显示什么 + 选哪个」，
/// 把第三方类型挡在接口之外，widget 测试就不用为了构造一条音轨去碰 media_kit。
@immutable
class PlayerAudioTrack {
  const PlayerAudioTrack({
    required this.id,
    required this.label,
    this.codec = '',
  });

  final String id;

  /// 人可读的名字，已经包含序号 / 语言 / 标题里的可用信息。
  final String label;

  /// 原始编码短名（aac / ac-3 …），展示时再翻译。
  final String codec;
}

/// 一条可选字幕轨。
///
/// 内嵌轨与外挂轨用同一个模型；[external] 只影响界面上的标注。
@immutable
class PlayerSubtitleTrack {
  const PlayerSubtitleTrack({
    required this.id,
    required this.label,
    this.language = '',
    this.codec = '',
    this.external = false,
  });

  final String id;

  /// 人可读的名字（容器里的标题 / 语言 / 序号 / 文件名）。
  final String label;

  final String language;
  final String codec;

  /// 是否是用户自己加载的外挂字幕。
  final bool external;
}

/// 一条可手动切换的跨源候选。
/// 与音轨同理，这里只暴露界面要用的三个字段，把 [SourceFallback] 那套
/// 定位信息留在状态层，弹层不需要知道线路下标是怎么算出来的。
@immutable
class PlayerSourceOption {
  const PlayerSourceOption({
    required this.id,
    required this.label,
    this.episodeLabel = '',
  });

  /// 资源站 id，切换时原样回传。
  final String id;

  /// 资源站名称。
  final String label;

  /// 匹配到的集（含线路名），用于说明「换过去是第几集」。
  final String episodeLabel;
}

/// [PlayerControls] 对播放器状态层的依赖面。
///
/// 控制层本身只关心「读状态 + 发命令」，不需要知道底下是 media_kit 还是别的
/// 实现。抽成接口后，键盘映射、手势分发、自动隐藏这些纯交互逻辑就能在
/// widget 测试里用一个内存假体驱动，而不必初始化原生播放器插件。
///
/// 生产环境传入的一直是 [PlayerController]，行为没有任何变化。
abstract class PlayerControlsBinding implements Listenable {
  // ---------------------------------------------------------------- 状态
  PlayTask get task;
  Duration get position;
  Duration get duration;
  double get positionRatio;
  double get seekRatio;
  double get rate;
  double get gestureVolume;
  double get gestureBrightness;
  String get fitLabel;

  bool get playing;
  bool get buffering;
  bool get starting;
  bool get locked;
  bool get seeking;
  bool get adjustingVolume;
  bool get adjustingBrightness;

  String? get error;
  String? get fallbackTrying;
  String? get fallbackNotice;
  String? get resolutionLabel;
  String? get fpsLabel;
  String? get videoCodec;
  String? get videoDecoder;
  String? get pixelFormat;
  String? get audioCodec;
  String? get audioChannels;
  int? get audioSampleRate;

  // ---------------------------------------------------------------- 音轨
  /// 可切换的音轨。只有一条时控制层不显示切换入口。
  List<PlayerAudioTrack> get audioTracks;

  /// 当前音轨 id，未知时为 null。
  String? get audioId;

  // ---------------------------------------------------------------- 字幕
  /// 可切换的字幕轨（内嵌 + 外挂）。没有任何字幕时为空。
  List<PlayerSubtitleTrack> get subtitleTracks;

  /// 当前字幕 id。`no` 表示关闭，`ext` 表示外挂，其余是内嵌轨。
  String get subtitleId;

  /// 是否有字幕在显示。
  bool get subtitleActive => subtitleId != 'no';

  /// 切换到某条字幕轨，传 `no` 关闭。
  Future<void> selectSubtitleTrack(String id);

  /// 从链接加载外挂字幕（SRT / ASS / VTT）。返回是否成功。
  Future<bool> loadSubtitleUrl(String url);

  /// 从本地路径加载外挂字幕。返回是否成功。
  Future<bool> loadSubtitlePath(String path);

  // ---------------------------------------------------------------- 换源
  /// 是否还有别的已启用资源站可换。只有一个源时控制层不显示入口。
  bool get canSwitchSource;

  /// 在其它资源站里找同一部片子的同一集。
  ///
  /// 可能比较慢（每站一次搜索），所以由弹层自己接住加载态。
  Future<List<PlayerSourceOption>> findAlternateSources();

  /// 切换到 [findAlternateSources] 返回的某个候选。
  Future<void> switchToSource(String sourceId);

  // ---------------------------------------------------------------- 定时关闭
  /// 定时关闭的剩余时长，没开定时为 null。
  Duration? get sleepRemaining;

  /// 是否设为「本集播完关」。
  bool get sleepAtEnd;

  // ---------------------------------------------------------------- 片头片尾
  /// 片头结束点（毫秒），0 表示没标记。
  int get introMs;

  /// 片尾开始点（毫秒），0 表示没标记。
  int get outroMs;

  /// 当前进度是否还在片头范围内。
  bool get inIntro;

  bool get autoSkipIntro;
  bool get autoSkipOutro;

  // ---------------------------------------------------------------- 命令
  Future<void> togglePlay();
  Future<void> seek(Duration target);
  Future<void> seekBy(Duration delta);
  Future<void> setRate(double value);
  Future<double?> stepVolume(double deltaPercent);
  Future<void> cycleFit();
  void toggleLock();
  Future<void> next();
  Future<void> previous();
  Future<void> selectEpisode(int lineIndex, int episodeIndex);
  Future<void> retry();

  Future<void> selectAudioTrack(String id);

  /// 设定定时关闭。[null] 或零时长表示取消。
  Future<void> setSleepTimer(Duration? remaining);
  Future<void> setSleepAtEnd(bool value);

  /// 把当前进度记为片头结束点 / 片尾开始点。
  Future<void> markIntroAt(Duration position);
  Future<void> markOutroAt(Duration position);
  Future<void> clearSkipMarks();

  /// 立刻跳到片头结束点。
  Future<void> skipIntro();

  Future<void> setAutoSkipIntro(bool value);
  Future<void> setAutoSkipOutro(bool value);

  /// 长按临时倍速：按下提速，松开恢复。
  Future<void> startBurstRate();
  Future<void> endBurstRate();

  // ---------------------------------------------------------------- 播放队列
  /// 当前队列快照（弹层直接读，不监听）。
  PlayerQueueSnapshot get queue;

  /// 跳到队列里某一条（按 key）：拉详情后开播。队列空或 key 不存在时什么都不做。
  Future<void> jumpToQueueEntry(String key);

  /// 从队列移除一条。
  Future<void> removeQueueEntry(String key);

  /// 清空整个队列。
  Future<void> clearQueue();

  // ---------------------------------------------------------------- 截图
  /// 抓当前帧存成 PNG，返回落盘路径（失败返回 null，调用方弹提示）。
  Future<String?> captureScreenshot();

  // ---------------------------------------------------------------- 链接
  /// 当前正在播的地址，没有则为 null。
  ///
  /// 是**最终交给内核的地址**（相对地址已补全、走了解析接口的也已拼好），
  /// 不是影片页里那个原始 `episode.url`。用户要复制的就是这个 —— 拿到
  /// 别的播放器里能直接播。
  ///
  /// 解析型片源（`parseApi`）拿到的会是带参数的解析地址，本身可能限时失效；
  /// 这点由调用方在界面上说明，这里只负责如实给出。
  String? get currentUrl;

  // ---------------------------------------------------------------- GIF
  /// 是否正在录 GIF。控制栏据此显示「停止录制」。
  bool get recordingGif;

  /// 开始录 GIF。已在录时返回 false。
  Future<bool> startGifRecording();

  /// 停止录制并落盘，返回路径（没在录或一帧没有时返回 null）。
  Future<String?> stopGifRecording();

  void startSeek();
  void updateSeek(Duration delta);
  void commitSeek();
  void cancelSeek();

  Future<void> startVerticalGesture({required bool isVolume});
  Future<void> updateVerticalGesture(double delta);
  Future<void> endVerticalGesture();
}
