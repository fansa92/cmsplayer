import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/logger.dart';
import '../../core/storage/app_dirs.dart';
import 'sync_payload.dart';

/// 同步前的本地快照。
///
/// 合并规则再稳，也挡不住远端文件本身被误操作覆盖成旧数据 ——
/// 那时的"正确合并"就是把本地也一起改回旧状态。同步前落一份全量快照，
/// 出了事能从 `backups/sync_*.json` 里翻回来。
///
/// 和 JsonStore 分开：备份目录不在 data/ 里，跟着 `cms_player/backups`，
/// 「清除缓存」不会顺手把它们删掉，但它们本身也占用磁盘，有上限。
class SyncBackupStore {
  SyncBackupStore._();

  static final SyncBackupStore instance = SyncBackupStore._();

  /// 最多留几份。多了也没人看，删了旧的就够回滚用。
  static const int keepCount = 5;

  /// 单个快照超过这个字节数就不写：payload 里可能有上千条记录，
  /// 真到这份上说明该做增量同步了，而不是往磁盘里堆全量副本。
  static const int maxBytes = 8 * 1024 * 1024;

  /// 测试注入点：指向一个临时目录，用例之间互不干扰。
  static Directory? overrideDirectory;

  Future<Directory> _dirFor() async {
    final Directory d = overrideDirectory ??
        Directory(p.join(AppDirs.root.path, 'backups'));
    if (!await d.exists()) {
      try {
        await d.create(recursive: true);
      } on Object catch (e) {
        AppLog.w('SyncBackup', 'create dir failed: $e');
      }
    }
    return d;
  }

  /// 同步前拍一份快照，返回文件路径；快照本身不可用时返回 null。
  ///
  /// 完全空（没有任何数据也没有墓碑）时不写：本地什么都没有时，
  /// 备份一个空文件没意义，还白占一个名额。
  Future<String?> snapshot(SyncPayload payload) async {
    final bool empty = payload.totalItems <= 0 && payload.tombstones.isEmpty;
    if (empty) return null;
    final String text = payload.encode();
    if (text.length > maxBytes) {
      AppLog.w('SyncBackup', 'snapshot too large (${text.length} B), skip');
      return null;
    }
    try {
      final Directory dir = await _dirFor();
      final String name =
          'sync_${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}.json';
      final File file = File(p.join(dir.path, name));
      await file.writeAsString(text, flush: true);
      await _trim(dir);
      return file.path;
    } on Object catch (e) {
      // 备份失败不该挡着同步本身，记下来继续。
      AppLog.e('SyncBackup', 'snapshot failed: $e');
      return null;
    }
  }

  /// 已有快照，按时间倒序（新的在前）。
  Future<List<File>> list() async {
    try {
      final Directory dir = await _dirFor();
      if (!await dir.exists()) return const <File>[];
      final List<File> files = await dir
          .list()
          .where((FileSystemEntity e) =>
              e is File && e.path.endsWith('.json'))
          .map((FileSystemEntity e) => e as File)
          .toList();
      files.sort((File a, File b) =>
          b.path.compareTo(a.path)); // 时间戳在文件名里
      return files;
    } on Object catch (e) {
      AppLog.w('SyncBackup', 'list failed: $e');
      return const <File>[];
    }
  }

  /// 恢复一份快照。返回其中各集合条数，供界面显示。
  Future<SyncPayload?> restore(File file) async {
    try {
      final String text = await file.readAsString();
      final SyncPayload? payload = SyncPayload.decode(text);
      if (payload == null) {
        AppLog.w('SyncBackup', 'restore failed: unreadable ${file.path}');
        return null;
      }
      return payload;
    } on Object catch (e) {
      AppLog.e('SyncBackup', 'restore ${file.path} failed: $e');
      return null;
    }
  }

  /// 只保留最近 [keepCount] 份，其余删掉。
  Future<void> _trim(Directory dir) async {
    try {
      final List<File> files = await dir
          .list()
          .where((FileSystemEntity e) =>
              e is File && e.path.endsWith('.json'))
          .map((FileSystemEntity e) => e as File)
          .toList();
      if (files.length <= keepCount) return;
      files.sort((File a, File b) =>
          b.path.compareTo(a.path)); // 新的在前
      for (final File old in files.skip(keepCount)) {
        try {
          await old.delete();
        } on Object catch (e) {
          AppLog.w('SyncBackup', 'delete old backup failed: $e');
        }
      }
    } on Object catch (e) {
      AppLog.w('SyncBackup', 'trim failed: $e');
    }
  }
}

/// 测试用：还原真实备份目录。
///
/// 单例里没有内存状态（每次都直接读写磁盘），所以只需要把注入点
/// 清掉，用例之间自然互不干扰。
void resetSyncBackupStoreForTest() {
  SyncBackupStore.overrideDirectory = null;
}