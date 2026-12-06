import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// 一段正在录制的 GIF。
///
/// 用法：构造后每拿到一帧 [addFrame]，最后 [finish] 出字节。
///
/// 刻意做得非常朴素 —— 抓帧、缩放、量化、编码四步串行，不开 isolate：
/// 一次录制只有几秒、几十帧，Dart 单线程上跑完是几十毫秒量级，引
/// isolate 只会让代码复杂一倍而收益几乎为零。
class GifRecorder {
  /// 建立录制器。
  ///
  /// [width] / [height] 是**输出**尺寸。不必与捕获画面一致：缩到 480px
  /// 宽左右，文件小、还够看清动作；缩放在这里做，调用方只管把
  /// media_kit 给的原始帧原样喂进来。
  GifRecorder({required this.width, required this.height});

  final int width;
  final int height;

  /// 目标帧率对应的帧间隔（厘秒，GIF 的时间单位就是这个）。
  ///
  /// 10fps：对「几秒钟的片段」足够流畅，文件比 24fps 小一半以上，
  /// 而聊天窗口里这个尺寸也看不出区别。
  static const int fps = 10;
  static const int _delayCs = 100 ~/ fps;

  /// 已落进动画的首帧。后续帧都通过 [img.Image.addFrame] 挂到它下面。
  img.Image? _head;

  /// 上一帧（已缩放到输出尺寸）的像素，用于「内容没变就跳过」。
  ///
  /// 暂停、静止画面时 mpv 仍会按期吐帧，全收进来会让 GIF 塞满重复帧：
  /// 文件白大几倍，播放时还看不出区别。
  Uint8List? _lastPixels;

  int _skipped = 0;
  int _taken = 0;

  /// 已收下的帧数（不含跳过的）。
  int get frameCount => _taken;

  /// 加入一帧。[bgra] 是 BGRA8888 字节，长度须等于 `srcW * srcH * 4`。
  ///
  /// 字节序是 BGRA —— 与 media_kit `Player.screenshot(format: null)` 的
  /// 输出一致，那正是本类预期的输入。内部做 BGRA→RGB 重排与缩放到
  /// [width] x [height]，调用方不需要自己处理。
  ///
  /// 返回是否真的收下了这一帧（缩放后与上一帧相同则不收）。
  bool addFrame(Uint8List bgra, {required int srcW, required int srcH}) {
    if (srcW <= 0 || srcH <= 0 || bgra.length < srcW * srcH * 4) {
      return false;
    }
    final img.Image frame = _toRgbImage(bgra, srcW, srcH);
    final bool same = _sameAsLast(frame);
    if (same) {
      _skipped++;
      return false;
    }
    _lastPixels = frame.toUint8List();
    final img.Image? head = _head;
    if (head == null) {
      _head = frame;
    } else {
      head.addFrame(frame);
    }
    _taken++;
    return true;
  }

  /// BGRA 原始字节 → image 包的 RGB [img.Image]，必要时缩放到输出尺寸。
  img.Image _toRgbImage(Uint8List bgra, int srcW, int srcH) {
    final Uint8List rgb = Uint8List(srcW * srcH * 3);
    for (int src = 0, dst = 0; src < bgra.length; src += 4, dst += 3) {
      rgb[dst] = bgra[src + 2]; // B -> R
      rgb[dst + 1] = bgra[src + 1]; // G -> G
      rgb[dst + 2] = bgra[src]; // R -> B
    }
    img.Image img0 = img.Image.fromBytes(
      width: srcW,
      height: srcH,
      bytes: rgb.buffer,
      numChannels: 3,
    );
    if (srcW != width || srcH != height) {
      // nearest 而不是 linear：10fps 的小图上看不出差别，而 nearest 快
      // 一个量级 —— 每帧都要缩一次，这个差距在几十帧上是实打实的。
      img0 = img.copyResize(
        img0,
        width: width,
        height: height,
        interpolation: img.Interpolation.nearest,
      );
    }
    img0.frameDuration = _delayCs;
    return img0;
  }

  /// 与上一帧逐字节比 RGB。alpha 恒为 255，不参与比较。
  bool _sameAsLast(img.Image frame) {
    final Uint8List? last = _lastPixels;
    if (last == null) return false;
    final Uint8List cur = frame.toUint8List();
    if (cur.length != last.length) return false;
    for (int i = 0; i < cur.length; i++) {
      if (cur[i] != last[i]) return false;
    }
    return true;
  }

  /// 编码成 GIF 字节。一帧都没收到时返回 null。
  ///
  /// [samplingFactor] 是量化采样因子：调色板已经小于 256 色时可以给个大
  /// 值换速度；默认 10 是 image 包自己在质量 / 速度之间的折中。
  Uint8List? finish({int samplingFactor = 10}) {
    final img.Image? head = _head;
    if (head == null) return null;
    return img.encodeGif(head, samplingFactor: samplingFactor);
  }

  /// 释放已积累的帧（失败或取消时调用）。
  void dispose() {
    _head = null;
    _lastPixels = null;
    _taken = 0;
  }

  /// 因为与上一帧相同而跳过的帧数（仅供日志）。
  int get skippedFrames => _skipped;
}