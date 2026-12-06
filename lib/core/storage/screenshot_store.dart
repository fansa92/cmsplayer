import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../constants.dart';
import 'app_dirs.dart';

/// 播放截图目录。
///
/// 截图存到 [AppDirs.root] 下独立的 `screenshots/`，与 `data/` 和
/// `cache/images` 并列：
///  * 不在 `cache/` 里 —— 图片缓存可以一键清掉，截图是用户主动留存的，
///    「清除缓存」不该连截图一起删；
///  * 不进 `data/` —— 那是要参与「备份导出」的 JSON，截图体积大、是二进制。
///
/// 文件名 `片名-线路-集名-YYYYMMDD-HHMMSS.png`，空格与非法字符替换成 `_`，
/// 桌面端可直接进剪贴板 / 拖进聊天窗口，移动端可挑到相册。
class ScreenshotStore {
  ScreenshotStore._();

  static final ScreenshotStore instance = ScreenshotStore._();

  static Directory? _override;

  @visibleForTesting
  static void overrideForTest(Directory dir) => _override = dir;

  @visibleForTesting
  static void resetForTest() => _override = null;

  static Future<Directory> _dir() async {
    final Directory? o = _override;
    if (o != null) return o;
    final Directory base =
        AppDirs.isReady ? AppDirs.root : AppDirs.fallback;
    final Directory dir = Directory(p.join(base.path, 'screenshots'));
    if (!await dir.exists()) {
      try {
        await dir.create(recursive: true);
      } on Object {
        // 只读环境退化为内存态，写入会自然失败并提示。
      }
    }
    return dir;
  }

  /// 把标题里的路径分隔符 / 空格 / 其它不适合进文件名的字符替换掉。
  static String _sanitize(String s) {
    String t = s.replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]'), '_');
    t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (t.isEmpty) return 'frame';
    // 太长会把一行目录挤爆，截断到 60 字符。
    if (t.length > 60) t = t.substring(0, 60).trimRight();
    return t;
  }

  /// 保存一帧，返回落盘的文件路径。
  ///
  /// [extension] 默认 `png`；GIF 动图录制传 `gif`。文件命名规则一致，
  /// 只有后缀不同 —— 目的就是让动图和截图像片一样按片名 / 线路 / 集名
  /// 分组躺在同一个目录里，用户翻文件时不用猜哪个是什么。
  ///
  /// 传空字节不写盘，返回 null。
  Future<String?> save({
    required List<int> bytes,
    required String showTitle,
    String lineName = '',
    String episodeName = '',
    String extension = 'png',
    DateTime? at,
  }) async {
    if (bytes.isEmpty) return null;
    final Directory dir = await _dir();
    final DateTime stamp = at ?? DateTime.now();
    final String show = _sanitize(showTitle);
    final String line = _sanitize(lineName);
    final String ep = _sanitize(episodeName);
    final String name = [
      show,
      if (line.isNotEmpty) line,
      if (ep.isNotEmpty) ep,
      _stamp(stamp),
    ].join('-') +
        '.$extension';
    final File file = File(p.join(dir.path, name));
    try {
      await file.writeAsBytes(bytes, flush: true);
      await enforceLimit(dir);
      return file.path;
    } on Object {
      return null;
    }
  }

  /// 按字节上限裁掉最旧的截图。默认 [K.defaultScreenshotMaxBytes]。
  Future<int> enforceLimit(Directory dir, {int? maxBytes}) async {
    final int limit = maxBytes ?? K.defaultScreenshotMaxBytes;
    final List<File> files = <File>[];
    try {
      await for (final entity in dir.list()) {
        if (entity is File && entity.path.endsWith('.png')) {
          files.add(entity);
        }
      }
    } on Object {
      return 0;
    }
    // 最旧的先删。
    files.sort(
        (File a, File b) => a.statSync().modified.compareTo(b.statSync().modified));
    int total = 0;
    for (final File f in files) {
      try {
        total += await f.length();
      } on Object {
        // 单个文件读不到大小就跳过。
      }
    }
    var removed = 0;
    for (final File f in files) {
      if (total <= limit) break;
      try {
        total -= await f.length();
        await f.delete();
        removed++;
      } on Object {
        // 删不掉就跳过，继续下一个。
      }
    }
    return removed;
  }

  static String _stamp(DateTime t) {
    String two(int v) => v < 10 ? '0$v' : '$v';
    return '${t.year}'
        '${two(t.month)}'
        '${two(t.day)}'
        '-'
        '${two(t.hour)}'
        '${two(t.minute)}'
        '${two(t.second)}';
  }
}
