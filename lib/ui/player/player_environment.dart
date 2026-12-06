import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:volume_controller/volume_controller.dart';

import '../../core/constants.dart';

/// [PlayerController] 与「外部世界」之间的一层薄封装。
///
/// 状态机本身（降级链、续播、自动下一集、进度节流、手势累加）是纯 Dart
/// 逻辑，但要验证它就得能控制四样东西：media_kit 的播放内核、系统音量 /
/// 亮度、当前时间、以及一次性定时器。把它们集中在这里后，单元测试只要
/// 换掉这一个 [PlayerController.environment]，就能在内存里驱动整条状态机，
/// 完全不必初始化 libmpv 或触碰任何平台通道。
///
/// 生产环境始终使用 [PlayerEnvironment.production]，行为与改造前一致。
class PlayerEnvironment {
  PlayerEnvironment({
    required this.createPlayer,
    required this.readVolume,
    required this.writeVolume,
    required this.readBrightness,
    required this.writeBrightness,
    required this.resetBrightness,
    required this.now,
    required this.createTimer,
    required this.fetchBytes,
    required this.readFileBytes,
  });

  /// 创建播放内核。生产是 `Player(configuration: ...)`；测试用
  /// `Player(platformPlayer: FakePlatformPlayer())` —— 这是 media_kit 自己
  /// 暴露的注入口，构造时不会创建任何原生播放器。
  ///
  /// [configuration] 由调用方按当前设置（硬解开关等）给出，这里不关心
  /// 内容，原样交给 `Player`。
  final Player Function(PlayerConfiguration configuration) createPlayer;

  /// 系统音量（0..1）。
  final Future<double> Function() readVolume;
  final Future<void> Function(double value) writeVolume;

  /// 应用亮度（0..1）。
  final Future<double> Function() readBrightness;
  final Future<void> Function(double value) writeBrightness;
  final Future<void> Function() resetBrightness;

  /// 当前时间。测试里用可控时钟推进，才能覆盖「8 秒节流」这类分支。
  final DateTime Function() now;

  /// 一次性定时器。测试里换成可手动触发的假定时器，避免 pending Timer。
  final Timer Function(Duration duration, void Function() callback) createTimer;

  /// 拉取外挂字幕的原始字节（按响应头里的编码再解码）。
  final Future<List<int>> Function(Uri uri) fetchBytes;

  /// 读本地字幕文件。测试里可以换成内存实现，不碰磁盘。
  final Future<List<int>> Function(String path) readFileBytes;

  /// 生产实现的播放内核配置。
  ///
  /// 关键项是 demuxer 缓存：media_kit 默认只给 32MB，资源站的小水管
  /// HTTP 直链下几秒低码率就见底，网络一抖就转圈。这里按 [K] 里的调优
  /// 参数放大，让弱网有几十秒的余量可吃、seek 尽量命中本地缓存。
  ///
  /// 注意这些属性只在**创建**内核时生效，运行中改设置需要重建内核；
  /// 本项目目前只有「硬解开关」一项需要重建，其余都是开播前就定好的。
  static PlayerConfiguration playerConfiguration({
    bool libass = false,
  }) =>
      PlayerConfiguration(
        title: 'CMSPlayer',
        // ASS 特效字幕（字体、描边、定位）需要 libass；默认关闭，纯文本
        // 字幕走 mpv 默认路径即可，开着会增大原生库。
        libass: libass,
        // 预读 / 回读缓存上限，见 [K.mpvBufferBytes]。
        bufferSize: K.mpvBufferBytes,
        // network-timeout 由 media_kit 固定设为 5 秒，这里只管缓存策略。
        // demuxer-max-back-bytes 与 bufferSize 在 media_kit 里是同一个值，
        // 想要「回读缓存比预读小」只能在 open() 之后用 setProperty 调，
        // 而每次 open 都要补一次不如直接接受等值：
        // 回读几秒复习台词完全够用，占满上限只在超长片源上才会发生。
        protocolWhitelist: const <String>[
          'file',
          'tcp',
          'tls',
          'http',
          'https',
          'crypto',
          'data',
        ],
      );

  /// 生产实现：全部走真实插件。
  static PlayerEnvironment production() => PlayerEnvironment(
        createPlayer: (PlayerConfiguration configuration) =>
            Player(configuration: configuration),
        readVolume: () => VolumeController.instance.getVolume(),
        writeVolume: (double v) => VolumeController.instance.setVolume(v),
        readBrightness: () => ScreenBrightness.instance.application,
        writeBrightness: (double v) =>
            ScreenBrightness.instance.setApplicationScreenBrightness(v),
        resetBrightness: () =>
            ScreenBrightness.instance.resetApplicationScreenBrightness(),
        now: () => DateTime.now(),
        createTimer: (Duration d, void Function() f) => Timer(d, f),
        fetchBytes: (Uri uri) async {
          final http.Response res = await http
              .get(uri, headers: <String, String>{'Accept': '*/*'})
              .timeout(const Duration(seconds: 20));
          if (res.statusCode < 200 || res.statusCode >= 300) {
            throw StateError('HTTP ${res.statusCode}');
          }
          return res.bodyBytes;
        },
        readFileBytes: (String path) => File(path).readAsBytes(),
      );
}
