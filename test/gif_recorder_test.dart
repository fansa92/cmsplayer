import 'dart:typed_data';

import 'package:cms_player/data/media/gif_recorder.dart';
import 'package:flutter_test/flutter_test.dart';

/// 造一帧 BGRA 像素。[tint] 让不同帧内容可区分。
Uint8List _bgraFrame(int w, int h, int tint) {
  final Uint8List b = Uint8List(w * h * 4);
  for (int i = 0; i < b.length; i += 4) {
    b[i] = (tint & 0xff); // B
    b[i + 1] = ((tint >> 8) & 0xff); // G
    b[i + 2] = ((tint >> 16) & 0xff); // R
    b[i + 3] = 255; // A
  }
  return b;
}

void main() {
  group('GifRecorder', () {
    test('空录制没有字节可出', () {
      final GifRecorder r = GifRecorder(width: 4, height: 4);
      expect(r.finish(), isNull);
      expect(r.frameCount, 0);
      r.dispose();
    });

    test('收到的帧按数量计入，跳帧不计', () {
      final GifRecorder r = GifRecorder(width: 8, height: 8);
      expect(r.addFrame(_bgraFrame(8, 8, 0x100000), srcW: 8, srcH: 8), isTrue);
      // 完全相同的内容：跳过。
      expect(r.addFrame(_bgraFrame(8, 8, 0x100000), srcW: 8, srcH: 8), isFalse);
      // 不同内容：收下。
      expect(r.addFrame(_bgraFrame(8, 8, 0x204080), srcW: 8, srcH: 8), isTrue);
      expect(r.frameCount, 2);
      expect(r.skippedFrames, 1);
      r.dispose();
    });

    test('尺寸不符的字节被拒，不当异常抛', () {
      final GifRecorder r = GifRecorder(width: 8, height: 8);
      // 声明 8x8 但只给了 4x4 的字节数：静默拒绝。
      expect(r.addFrame(_bgraFrame(4, 4, 1), srcW: 8, srcH: 8), isFalse);
      // 非正尺寸同样拒绝。
      expect(r.addFrame(Uint8List(64), srcW: 0, srcH: 8), isFalse);
      r.dispose();
    });

    test('源尺寸与输出尺寸不同时缩放到目标尺寸', () {
      final GifRecorder r = GifRecorder(width: 16, height: 16);
      // 源是 32x32，应被缩到 16x16。
      expect(
        r.addFrame(_bgraFrame(32, 32, 0x305060), srcW: 32, srcH: 32),
        isTrue,
      );
      final Uint8List? bytes = r.finish();
      expect(bytes, isNotNull);
      // GIF 魔数 'GIF8'。
      expect(bytes!.take(4), <int>[0x47, 0x49, 0x46, 0x38]);
      r.dispose();
    });

    test('encodeGif 产出合法的 GIF89a 头', () {
      final GifRecorder r = GifRecorder(width: 16, height: 16);
      r.addFrame(_bgraFrame(16, 16, 0x102030), srcW: 16, srcH: 16);
      r.addFrame(_bgraFrame(16, 16, 0x405060), srcW: 16, srcH: 16);
      final Uint8List? bytes = r.finish();
      expect(bytes, isNotNull);
      expect(bytes!.length, greaterThan(10));
      // GIF89a。
      expect(bytes.take(6), <int>[
        0x47,
        0x49,
        0x46,
        0x38,
        0x39,
        0x61,
      ]);
      r.dispose();
    });

    test('alpha 不参与重复帧判定', () {
      final GifRecorder r = GifRecorder(width: 4, height: 4);
      final Uint8List a = _bgraFrame(4, 4, 0x000000);
      final Uint8List b = _bgraFrame(4, 4, 0x000000);
      // 同 RGB，只改 alpha：仍视为相同帧。
      for (int i = 3; i < b.length; i += 4) {
        b[i] = 128;
      }
      expect(r.addFrame(a, srcW: 4, srcH: 4), isTrue);
      expect(r.addFrame(b, srcW: 4, srcH: 4), isFalse);
      r.dispose();
    });
  });
}