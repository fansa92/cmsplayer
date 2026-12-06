import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:cms_player/core/storage/settings_store.dart';
import 'package:cms_player/data/sync/sync_backup_store.dart';
import 'package:cms_player/data/sync/sync_payload.dart';
import 'package:cms_player/data/sync/sync_transport.dart';
import 'package:cms_player/state/favorites_store.dart';
import 'package:cms_player/state/history_store.dart';
import 'package:cms_player/state/source_store.dart';
import 'package:cms_player/state/sync_store.dart';

import 'helpers/fakes.dart';

/// 第一批同步优化：启动即刻同步、失败指数退避、同步前快照。
///
/// 三个主题各守一件最容易回归的事：
///  * 即刻同步：数据过期（超过间隔三分之一）时 startAutoSync 立刻补一次，
///    新鲜的就不补；地址没填直接拒绝。
///  * 退避：失败按 30/120/600 秒递增，成功递减，归零后倒计时清零。
///  * 快照：同步前落一份本地全量，最多 5 份，空数据不写。
void main() {
  useIsolatedStores();

  /// 每个用例一套独立备份目录，互不干扰。
  ///
  /// 挂在 'cms_bk_' 前缀下而不是光秃秃的 createTempSync：这个环境的
  /// TMPDIR 指向仓库内的沙箱目录，`useIsolatedStores` 的 JsonStore 也在
  /// 同一片区域创建临时目录，名字撞上车时双方删目录会互相踩。
  void isolateBackups() {
    final Directory dir = Directory.systemTemp.createTempSync('cms_bk_');
    SyncBackupStore.overrideDirectory = dir;
    addTearDown(() {
      resetSyncBackupStoreForTest();
      try {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      } on Object {
        // 目录已被别处清掉：这里的目标只是不留垃圾，删不掉就算了。
      }
    });
  }

  group('启动即刻同步', () {
    test('没填 WebDAV 地址时拒绝启动', () async {
      final SyncStore sync = _store();
      addTearDown(sync.dispose);

      final bool ok = await sync.startAutoSync(intervalMinutes: 30);

      expect(ok, isFalse);
      expect(sync.autoSyncRunning, isFalse);
      expect(sync.retryInSeconds, 0);
    });

    test('间隔为 0 时拒绝启动', () async {
      final SyncStore sync = _store();
      addTearDown(sync.dispose);
      sync.webdavUrl = 'https://dav.example.com/dav';

      final bool ok = await sync.startAutoSync(intervalMinutes: 0);

      expect(ok, isFalse);
      expect(sync.autoSyncRunning, isFalse);
    });

    test('从没同步过（无基线）时启动会立刻补一次', () async {
      isolateBackups();
      final FakeSyncTransport t = FakeSyncTransport();
      final SyncStore sync = _store(factory: () => t);
      addTearDown(sync.dispose);
      sync.webdavUrl = 'https://dav.example.com/dav';
      sync.lastSyncAt = null;

      final bool ok = await sync.startAutoSync(intervalMinutes: 30);

      expect(ok, isTrue);
      await sync.awaitAutoSyncForTest();
      expect(t.downloads, 1);
    });

    test('用户主动开启时无论新旧都立刻跑一次', () async {
      isolateBackups();
      final FakeSyncTransport t = FakeSyncTransport();
      final SyncStore sync = _store(factory: () => t);
      addTearDown(sync.dispose);
      sync.webdavUrl = 'https://dav.example.com/dav';
      sync.lastSyncAt = DateTime.now().subtract(const Duration(minutes: 1));

      final bool ok = await sync.startAutoSync(intervalMinutes: 30);
      await sync.awaitAutoSyncForTest();

      expect(ok, isTrue);
      expect(t.downloads, 1);
    });

    test('启动恢复时数据新鲜（1 分钟前同步过）不补跑', () async {
      isolateBackups();
      final FakeSyncTransport t = FakeSyncTransport();
      final SyncStore sync = _store(factory: () => t);
      addTearDown(sync.dispose);
      sync.webdavUrl = 'https://dav.example.com/dav';
      sync.lastSyncAt = DateTime.now().subtract(const Duration(minutes: 1));

      final bool ok = await sync.resumeAutoSync(intervalMinutes: 30);
      await sync.awaitAutoSyncForTest();

      expect(ok, isTrue);
      expect(sync.autoSyncRunning, isTrue);
      expect(t.downloads, 0);
    });

    test('启动恢复时超过间隔三分之一（间隔 30 分钟、20 分钟没同步）补跑', () async {
      isolateBackups();
      final FakeSyncTransport t = FakeSyncTransport();
      final SyncStore sync = _store(factory: () => t);
      addTearDown(sync.dispose);
      sync.webdavUrl = 'https://dav.example.com/dav';
      sync.lastSyncAt = DateTime.now().subtract(const Duration(minutes: 20));

      await sync.resumeAutoSync(intervalMinutes: 30);
      await sync.awaitAutoSyncForTest();

      expect(t.downloads, 1);
    });

    test('边界：恰好等于三分之一不算过期', () async {
      final SyncStore sync = _store();
      addTearDown(sync.dispose);
      // 30 分钟的三分之一 = 10 分钟；等于阈值时不该补跑。
      expect(
        sync.isStaleFor(const Duration(minutes: 30)) &&
            sync.lastSyncAt != null,
        isFalse, // lastSyncAt 为 null 时 isStaleFor 恒为 false
      );

      sync.lastSyncAt =
          DateTime.now().subtract(const Duration(minutes: 10));
      expect(sync.isStaleFor(const Duration(minutes: 30)), isFalse);

      sync.lastSyncAt =
          DateTime.now().subtract(const Duration(minutes: 10, seconds: 1));
      expect(sync.isStaleFor(const Duration(minutes: 30)), isTrue);
    });
  });

  group('失败指数退避', () {
    test('连续失败后重试间隔按 30/120/600 秒递增并封顶', () async {
      isolateBackups();
      final FakeSyncTransport t = FakeSyncTransport(
        downloadError: const SyncException('网络不可达'),
      );
      final SyncStore sync = _store(factory: () => t);
      addTearDown(sync.dispose);
      sync
        ..webdavUrl = 'https://dav.example.com/dav'
        ..overrideRetryDelay = Duration.zero; // 定时器立即触发，不真的等
      sync.lastSyncAt = DateTime.now().subtract(const Duration(hours: 2));

      await sync.startAutoSync(intervalMinutes: 30);
      await sync.awaitAutoSyncForTest();

      // 第一轮失败 → 30 秒档
      expect(sync.retryInSeconds, greaterThan(0));
      expect(sync.retryInSeconds, lessThanOrEqualTo(30));

      // 第二轮失败 → 120 秒档
      await sync.driveRetryForTest();
      expect(sync.retryInSeconds, greaterThan(30));
      expect(sync.retryInSeconds, lessThanOrEqualTo(120));

      // 第三轮失败 → 600 秒档
      await sync.driveRetryForTest();
      expect(sync.retryInSeconds, greaterThan(120));
      expect(sync.retryInSeconds, lessThanOrEqualTo(600));

      // 继续失败停在 600，不会无限拉长。
      await sync.driveRetryForTest();
      expect(sync.retryInSeconds, lessThanOrEqualTo(600));
      expect(t.downloads, 4);
    });

    test('同步成功后重试倒计时清零', () async {
      isolateBackups();
      final FakeSyncTransport bad = FakeSyncTransport(
        downloadError: const SyncException('boom'),
      );
      final SyncStore sync = _store(factory: () => bad);
      addTearDown(sync.dispose);
      sync
        ..webdavUrl = 'https://dav.example.com/dav'
        ..overrideRetryDelay = Duration.zero;
      sync.lastSyncAt = DateTime.now().subtract(const Duration(hours: 2));

      await sync.startAutoSync(intervalMinutes: 30);
      await sync.awaitAutoSyncForTest();
      expect(sync.retryInSeconds, greaterThan(0));

      final FakeSyncTransport good = FakeSyncTransport();
      sync.autoTransportFactory = () => good;
      await sync.driveRetryForTest();

      expect(sync.retryInSeconds, 0);
      expect(sync.lastError, isNull);
      expect(good.downloads, 1);
    });

    test('stopAutoSync 会清掉重试计时器', () async {
      isolateBackups();
      final FakeSyncTransport t = FakeSyncTransport(
        downloadError: const SyncException('x'),
      );
      final SyncStore sync = _store(factory: () => t);
      addTearDown(sync.dispose);
      sync
        ..webdavUrl = 'https://dav.example.com/dav'
        ..overrideRetryDelay = Duration.zero;
      sync.lastSyncAt = DateTime.now().subtract(const Duration(hours: 2));

      await sync.startAutoSync(intervalMinutes: 30);
      await sync.awaitAutoSyncForTest();
      expect(sync.retryInSeconds, greaterThan(0));

      sync.stopAutoSync();
      expect(sync.retryInSeconds, 0);
      expect(sync.autoSyncRunning, isFalse);
    });
  });

  group('同步前快照', () {
    test('空数据不写快照', () async {
      isolateBackups();
      final String? path = await SyncBackupStore.instance.snapshot(
        SyncPayload.empty(),
      );
      expect(path, isNull);
      expect(await SyncBackupStore.instance.list(), isEmpty);
    });

    test('有数据时写一份，且能原样读回', () async {
      isolateBackups();
      final SyncPayload p = SyncPayload(
        updatedAt: DateTime(2026, 3, 1, 12),
        tombstones: <String, Map<String, int>>{
          'favorites': <String, int>{'gone': 12345},
        },
      );

      final String? path = await SyncBackupStore.instance.snapshot(p);
      expect(path, isNotNull);

      final List<File> files = await SyncBackupStore.instance.list();
      expect(files, hasLength(1));
      final SyncPayload? back =
          await SyncBackupStore.instance.restore(files.first);
      expect(back, isNotNull);
      expect(back!.tombstones['favorites']!['gone'], 12345);
    });

    test('超过 5 份时裁掉最旧的', () async {
      isolateBackups();
      final SyncPayload p = SyncPayload(
        updatedAt: DateTime(2026, 3, 1, 12),
        tombstones: <String, Map<String, int>>{
          'favorites': <String, int>{'k': 1},
        },
      );
      // 连续拍 8 份，每次都该裁掉最旧的，只留最近 keepCount 份。
      for (int i = 0; i < 8; i++) {
        await SyncBackupStore.instance.snapshot(p);
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      final List<File> files = await SyncBackupStore.instance.list();
      expect(files, hasLength(SyncBackupStore.keepCount));
    });

    test('快照文件损坏时 restore 返回 null，不抛', () async {
      isolateBackups();
      final Directory dir = SyncBackupStore.overrideDirectory!;
      final File broken = File('${dir.path}/sync_deadbeef.json');
      await broken.writeAsString('{ 这不是合法 JSON');

      final SyncPayload? back =
          await SyncBackupStore.instance.restore(broken);
      expect(back, isNull);
    });

    test('手动同步也会先拍快照', () async {
      isolateBackups();
      final FakeSyncTransport t = FakeSyncTransport();
      final SyncStore sync = _store(factory: () => t);
      addTearDown(sync.dispose);
      sync.webdavUrl = 'https://dav.example.com/dav';

      await sync.runWith(t);

      final List<File> snaps = await SyncBackupStore.instance.list();
      expect(snaps, isNotEmpty);
    });
  });
}

SyncStore _store({SyncTransport Function()? factory}) {
  final SettingsStore settings = SettingsStore();
  final SyncStore sync = SyncStore(
    settings,
    HistoryStore(),
    FavoritesStore(),
    SourceStore(settings),
  );
  sync.autoTransportFactory = factory;
  return sync;
}

/// 记录调用的假通道。可按需让 download 失败，用来驱动退避逻辑。
class FakeSyncTransport implements SyncTransport {
  FakeSyncTransport({this.downloadError, this.remote});

  final Object? downloadError;
  final SyncPayload? remote;

  int downloads = 0;
  int uploads = 0;
  bool closed = false;

  @override
  String get label => 'Fake';

  @override
  Future<SyncPayload?> download() async {
    downloads++;
    if (downloadError != null) throw downloadError!;
    return remote;
  }

  @override
  Future<SyncPayload?> upload(SyncPayload payload) async {
    uploads++;
    return null;
  }

  @override
  void close() => closed = true;
}