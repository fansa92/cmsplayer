import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:cms_player/core/storage/settings_store.dart';
import 'package:cms_player/data/models/play_record.dart';
import 'package:cms_player/data/sync/sync_backup_store.dart';
import 'package:cms_player/data/sync/sync_payload.dart';
import 'package:cms_player/data/sync/sync_service.dart';
import 'package:cms_player/data/sync/sync_transport.dart';
import 'package:cms_player/state/favorites_store.dart';
import 'package:cms_player/state/history_store.dart';
import 'package:cms_player/state/source_store.dart';
import 'package:cms_player/state/sync_store.dart';

import 'helpers/fakes.dart';

/// 第二批同步优化：启动静默同步、同步阶段提示。
///
/// 两条主线：
///  * 静默同步：不挑开关、失败不打扰、只在真的有变化时留结果；
///  * 阶段：SyncService 按四步回调，SyncStore 转成 phase + transportLabel，
///    同步结束后两者都清空。
void main() {
  useIsolatedStores();

  void isolateBackups() {
    final Directory dir = Directory.systemTemp.createTempSync('cms_bk_');
    SyncBackupStore.overrideDirectory = dir;
    addTearDown(() {
      resetSyncBackupStoreForTest();
      try {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      } on Object {
        // 目录可能已被清掉；这里只求不留垃圾。
      }
    });
  }

  SyncStore storeWith({required SyncTransport Function() factory}) {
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

  group('SyncService 阶段回调', () {
    test('一次成功同步按顺序经过四个阶段并以 done 收尾', () async {
      final List<SyncPhase> seen = <SyncPhase>[];
      await SyncService.run(_PhaseSpy(), onProgress: seen.add);
      expect(
        seen,
        <SyncPhase>[
          SyncPhase.readingLocal,
          SyncPhase.downloading,
          SyncPhase.uploading,
          SyncPhase.writingLocal,
          SyncPhase.done,
        ],
      );
    });

    test('不传回调时照常跑完，不抛', () async {
      final _PhaseSpy t = _PhaseSpy();
      final SyncOutcome outcome = await SyncService.run(t, onProgress: null);
      expect(outcome.firstTime, isTrue); // 远端没数据
    });

    test('拉取失败时阶段停在 downloading，done 不会被调用', () async {
      final List<SyncPhase> seen = <SyncPhase>[];
      await expectLater(
        SyncService.run(
          _PhaseSpy(downloadError: const SyncException('网络断了')),
          onProgress: seen.add,
        ),
        throwsA(isA<SyncException>()),
      );
      expect(seen.last, SyncPhase.downloading);
      expect(seen, isNot(contains(SyncPhase.done)));
    });

    test('推送失败时阶段停在 uploading', () async {
      final List<SyncPhase> seen = <SyncPhase>[];
      await expectLater(
        SyncService.run(
          _PhaseSpy(uploadError: const SyncException('满了')),
          onProgress: seen.add,
        ),
        throwsA(isA<SyncException>()),
      );
      expect(seen.last, SyncPhase.uploading);
    });
  });

  group('SyncStore 阶段状态', () {
    test('手动同步过程中 phase 会推进，结束后清空', () async {
      isolateBackups();
      final SyncStore sync = storeWith(factory: _PhaseSpy.new);
      addTearDown(sync.dispose);

      expect(sync.phase, isNull);
      expect(sync.transportLabel, isEmpty);

      await sync.runWith(_PhaseSpy());

      // 同步结束后一切归零：界面不该残留一个"正在同步"的假状态。
      expect(sync.busy, isFalse);
      expect(sync.phase, isNull);
      expect(sync.transportLabel, isEmpty);
      expect(sync.lastError, isNull);
      expect(sync.lastMessage, contains('已是最新'));
    });

    test('同步过程中能观察到中间阶段与通道名', () async {
      isolateBackups();
      final _SlowSpy t = _SlowSpy();
      final SyncStore sync = storeWith(factory: _SlowSpy.new);
      addTearDown(sync.dispose);

      final Future<void> f = sync.runWith(t);
      // 等它进入"拉取"阶段再断言：这是唯一一个会被 await 挂住的窗口。
      for (int i = 0; i < 200 && sync.phase != SyncPhase.downloading; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(sync.phase, SyncPhase.downloading);
      expect(sync.busy, isTrue);
      expect(sync.transportLabel, '慢通道');
      t.release();

      await f;
      expect(sync.phase, isNull);
    });

    test('失败后 phase 与 transportLabel 同样清空', () async {
      isolateBackups();
      final _PhaseSpy t = _PhaseSpy(
        downloadError: const SyncException('连不上'),
      );
      final SyncStore sync = storeWith(factory: _PhaseSpy.new);
      addTearDown(sync.dispose);

      await sync.runWith(t);

      expect(sync.phase, isNull);
      expect(sync.transportLabel, isEmpty);
      expect(sync.lastError, '连不上');
    });
  });

  group('启动静默同步', () {
    test('没填 WebDAV 地址时什么都不做', () async {
      isolateBackups();
      final SyncStore sync = storeWith(factory: _PhaseSpy.new);
      addTearDown(sync.dispose);
      sync.webdavUrl = '';

      await sync.silentSyncOnStart();

      expect(sync.busy, isFalse);
      expect(sync.lastError, isNull);
      expect(sync.lastMessage, isNull);
      expect(sync.lastSyncAt, isNull);
    });

    test('不看自动同步开关：开关关着也照样同步', () async {
      isolateBackups();
      final SettingsStore settings = SettingsStore();
      final SyncStore sync = SyncStore(
        settings,
        HistoryStore(),
        FavoritesStore(),
        SourceStore(settings),
      );
      addTearDown(sync.dispose);
      sync
        ..webdavUrl = 'https://dav.example.com/dav'
        ..autoTransportFactory = _PhaseSpy.new;
      // 明确没开自动同步。
      expect(sync.autoSyncRunning, isFalse);

      await sync.silentSyncOnStart();

      expect(sync.lastSyncAt, isNotNull);
      expect(sync.lastError, isNull);
    });

    test('网络失败时静默：不设 lastError，只留空', () async {
      isolateBackups();
      final SyncStore sync = storeWith(
        factory: () => _PhaseSpy(downloadError: const SyncException('超时')),
      );
      addTearDown(sync.dispose);
      sync.webdavUrl = 'https://dav.example.com/dav';

      await sync.silentSyncOnStart();

      // 关键：不能把错误甩给用户看，也不能留下半截状态。
      expect(sync.lastError, isNull);
      expect(sync.busy, isFalse);
      expect(sync.phase, isNull);
      expect(sync.lastSyncAt, isNull);
    });

    test('有变化时留一条 lastMessage，用户下次打开同步页能看到', () async {
      isolateBackups();
      final _PhaseSpy t = _PhaseSpy(
        remote: SyncPayload(
          updatedAt: DateTime(2026, 4, 1, 12),
        ).copyWithHistoryCount(1),
      );
      final SyncStore sync = storeWith(factory: () => t);
      addTearDown(sync.dispose);
      sync.webdavUrl = 'https://dav.example.com/dav';

      await sync.silentSyncOnStart();

      expect(sync.lastMessage, contains('启动时已同步'));
      expect(sync.lastMessage, contains('新增'));
      expect(sync.phase, isNull);
    });

    test('没有变化时不写 lastMessage，免得每次启动都弹一次', () async {
      isolateBackups();
      final _PhaseSpy t = _PhaseSpy();
      final SyncStore sync = storeWith(factory: () => t);
      addTearDown(sync.dispose);
      sync.webdavUrl = 'https://dav.example.com/dav';

      await sync.silentSyncOnStart();

      expect(sync.lastMessage, isNull);
      expect(sync.phase, isNull);
      expect(sync.lastSyncAt, isNotNull);
    });
  });
}

/// 可编排成败的假通道。阶段序列由 onProgress 回调记录，
/// 通道本身只负责在恰当的步骤抛错。
class _PhaseSpy implements SyncTransport {
  _PhaseSpy({
    this.remote,
    this.downloadError,
    this.uploadError,
  });

  final SyncPayload? remote;
  final Object? downloadError;
  final Object? uploadError;

  @override
  String get label => '假通道';

  @override
  Future<SyncPayload?> download() async {
    if (downloadError != null) throw downloadError!;
    return remote;
  }

  @override
  Future<SyncPayload?> upload(SyncPayload payload) async {
    if (uploadError != null) throw uploadError!;
    return null;
  }

  @override
  void close() {}
}

/// 把远端特意弄得"比本地新"，用来制造一次真实的 diff 变化。
extension on SyncPayload {
  SyncPayload copyWithHistoryCount(int n) => SyncPayload(
        updatedAt: updatedAt,
        history: <PlayRecord>[
          for (int i = 0; i < n; i++)
            PlayRecord(
              key: '来自远端$i',
              sourceId: 's',
              sourceName: '远端站',
              vodId: '$i',
              vodName: '远端影片$i',
              updatedAt: updatedAt.add(const Duration(seconds: 1)),
            ),
        ],
        favorites: favorites,
        sources: sources,
        tombstones: tombstones,
      );
}

/// 会在 download 上挂住、直到被 release 的通道，用来稳定观察中间阶段。
class _SlowSpy implements SyncTransport {
  final Completer<void> _gate = Completer<void>();

  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  String get label => '慢通道';

  @override
  Future<SyncPayload?> download() async {
    await _gate.future;
    return null;
  }

  @override
  Future<SyncPayload?> upload(SyncPayload payload) async => null;

  @override
  void close() {}
}