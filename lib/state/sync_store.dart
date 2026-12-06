import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/constants.dart';
import '../../core/logger.dart';
import '../../core/storage/settings_store.dart';
import '../../core/utils/responsive.dart';
import '../../data/sync/lan_transport.dart';
import '../../data/sync/sync_backup_store.dart';
import '../../data/sync/sync_merge.dart';
import '../../data/sync/sync_payload.dart';
import '../../data/sync/sync_service.dart';
import '../../data/sync/sync_transport.dart';
import '../../data/sync/webdav_transport.dart';
import 'favorites_store.dart';
import 'history_store.dart';
import 'source_store.dart';

/// 同步配置与执行状态。
///
/// 这一层只负责"读写配置 + 调 [SyncService] + 通知 UI"，
/// 合并规则全在 [SyncMerger] 里，两边共用同一套逻辑。
class SyncStore extends ChangeNotifier {
  SyncStore(
    this._settings,
    this._history,
    this._favorites,
    this._sources,
  );

  final SettingsStore _settings;
  final HistoryStore _history;
  final FavoritesStore _favorites;
  final SourceStore _sources;

  /// 自动同步用的通道工厂。默认构造真的 WebDAV；测试注入一个假通道，
  /// 用来确定性地观察「启动即刻同步」「失败退避」的行为。
  ///
  /// 之所以是工厂而不是常量：每一轮同步都要新开连接，复用同一个
  /// 实例会让 close() 之后的下一轮拿到已关闭的 client。
  SyncTransport Function()? autoTransportFactory;

  /// 测试用：把重试的等待时长整体缩短，让退避逻辑能同步跑完。
  /// 生产环境始终是 null，走真实秒数。倒计时显示的仍是逻辑档位
  /// （30/120/600 秒），不受这个缩放影响 —— 界面上的数字必须和
  /// 用户实际会等到的时长一致，只改定时器的触发快慢。
  Duration? overrideRetryDelay;

  /// 局域网客户端工厂。默认构造真的 [LanClient]；测试注入一个用假
  /// http.Client 的实例，用来验证配对码真的进了请求头。
  ///
  /// 与 [autoTransportFactory] 同样的理由：每一轮同步新开一个，
  /// 复用会让 close() 之后的下一轮拿到已关闭的 client。
  LanClient Function(String host, int port, String pairCode)?
      lanClientFactory;

  /// 测试用：立刻跑一次「到点的重试」，并等它结束。
  ///
  /// 生产环境由 [_retryTimer] 在退避时长后自己触发；测试把
  /// [overrideRetryDelay] 设为 0 之后调这个方法，即可同步观察
  /// 重试的档位变化，不必在用例里真的等几十秒。
  Future<void> driveRetryForTest() async {
    _retryTimer?.cancel();
    _retryTimer = null;
    await _autoRun();
  }

  /// 测试用：等当前这一轮「fire-and-forget」的自动同步真正跑完。
  ///
  /// [startAutoSync] 里为了不阻塞调用方，立即同步是 unawaited 的；
  /// 测试要断言它跑没跑、跑了几次，就得有个确定性的等待点。
  /// 没有在跑的任务时立即返回。
  Future<void> awaitAutoSyncForTest() async {
    final Future<void>? pending = _pendingAutoRun;
    if (pending == null) return;
    await pending;
  }

  /// 由 [startAutoSyncCore] / [driveRetryForTest] 记录当前这轮自动同步，
  /// 供 [awaitAutoSyncForTest] 等待。生产环境没人调它，无副作用。
  Future<void>? _pendingAutoRun;

  void _trackAutoRun() {
    final Future<void> run = _autoRun();
    _pendingAutoRun = run;
    // 结束后清空，避免 [awaitAutoSyncForTest] 等到一个早已完成的旧 future
    /// 而错过新一轮。
    unawaited(run.then((_) {
      if (_pendingAutoRun == run) _pendingAutoRun = null;
    }));
  }

  String webdavUrl = '';
  String webdavUser = '';
  String webdavPass = '';
  String webdavPath = K.defaultWebDavPath;
  String lanHost = '';
  int lanPort = K.defaultLanPort;
  String deviceName = '';

  /// 本机作为局域网主机时的配对码。空表示主机没开 / 没在跑。
  ///
  /// 只在 [startHost] 期间有效，[stopHost] 清空 —— 配对码跟着主机
  /// 生命周期走，界面只显示"当前这几个数字"，避免用户关掉主机后
  /// 还照着旧码去连。
  String lanPairCode = '';
  DateTime? lastSyncAt;

  bool busy = false;
  bool hosting = false;
  bool discovering = false;
  String? lastError;
  String? lastMessage;

  /// 当前同步阶段（不在同步中时为 null）。
  ///
  /// 自动同步也走 [runWith]，所以它同样会经过这里 —— 后台同步时
  /// 用户打开同步页也能看到具体卡在哪一步，而不是只有一个转圈。
  SyncPhase? phase;

  /// 当前这轮同步用的通道名（'WebDAV' / '局域网 x.x.x.x'）。
  /// 和 [phase] 一起给，阶段提示才知道该说"从哪拉"。
  String transportLabel = '';

  List<LanPeer> peers = const <LanPeer>[];

  LanHost? _host;
  bool _disposed = false;

  /// 自动同步定时器。只有 WebDAV 配置了地址 + 开关打开才挂。
  Timer? _autoTimer;
  int _autoMinutes = 0;

  /// 自动同步是否在跑（界面显示用）。
  bool get autoSyncRunning => _autoTimer != null;

  /// 当前自动同步间隔（分钟），0 表示没开。
  int get autoSyncIntervalMinutes => _autoMinutes;

  /// 重试用的定时器。和 [_autoTimer] 分开，避免互相取消。
  Timer? _retryTimer;

  /// 已经连续失败几轮了。成功后归零，用来挑退避档位。
  int _retryCount = 0;

  /// 退避档位（秒）。递增到顶就停在那儿，不会无限拉长。
  static const List<int> _retryBackoff = <int>[30, 120, 600];

  /// 界面显示：下一次重试还要等多少秒（0 表示没安排重试）。
  int get retryInSeconds =>
      _retryTimer == null ? 0 : _retrySecondsLeft();

  DateTime _retryAt = DateTime.now();

  int _retrySecondsLeft() {
    final Duration d = _retryAt.difference(DateTime.now());
    return d.isNegative ? 0 : d.inSeconds;
  }

  /// 距离上次同步多久了（毫秒）。0 表示从没同步过。
  int get sinceLastSyncMs => lastSyncAt == null
      ? 0
      : DateTime.now().difference(lastSyncAt!).inMilliseconds;

  /// 距上次同步是否已超过给定间隔的三分之一。
  /// 用来判断启动时要不要立刻补一次。
  bool isStaleFor(Duration interval) =>
      lastSyncAt != null && sinceLastSyncMs > interval.inMilliseconds ~/ 3;

  /// 启动自动同步。
  ///
  /// 先校验前提：WebDAV 地址非空。没有地址时直接返回 false，不挂定时器。
  /// 间隔变了会重建定时器（停旧的、起新的）。
  ///
  /// [intervalMinutes] 为 0 或负数表示关闭。
  Future<bool> startAutoSync({required int intervalMinutes}) async {
    return startAutoSyncCore(
      intervalMinutes: intervalMinutes,
      immediate: true,
    );
  }

  /// 应用启动时恢复自动同步。
  ///
  /// 和 [startAutoSync] 的区别只在「要不要立刻跑」：启动恢复是用户
  /// 没在上次退出前留意的静默流程，只有本地数据已经过期（超过间隔的
  /// 三分之一）才值得立刻补一次，否则白开一次网络请求。
  /// 而用户主动开开关时必须马上给反馈，所以 [startAutoSync] 恒为 true。
  Future<bool> resumeAutoSync({required int intervalMinutes}) async {
    return startAutoSyncCore(
      intervalMinutes: intervalMinutes,
      immediate: lastSyncAt == null || isStaleFor(Duration(minutes: intervalMinutes)),
    );
  }

  Future<bool> startAutoSyncCore({
    required int intervalMinutes,
    required bool immediate,
  }) async {
    final int minutes = intervalMinutes > 0 ? intervalMinutes : 0;
    if (minutes <= 0) {
      stopAutoSync();
      return false;
    }
    final String url = webdavUrl.trim();
    if (url.isEmpty) {
      stopAutoSync();
      return false;
    }
    // 间隔没变且已经在跑，且不需要立刻补 → 什么都不做。
    final bool alreadyRunning =
        _autoTimer != null && _autoMinutes == minutes;
    if (alreadyRunning && !immediate) return true;
    stopAutoSync();
    _autoMinutes = minutes;
    _autoTimer = Timer.periodic(
      Duration(minutes: minutes),
      (_) => _trackAutoRun(),
    );
    // 开启时立刻跑一次，不等第一个周期（否则用户开了要等 N 分钟才生效）。
    if (immediate) _trackAutoRun();
    return true;
  }

  /// 停掉自动同步（不改 [webdavUrl] 配置）。
  ///
  /// 重试计时器也一并停掉：用户关了自动同步，就不该再有一个
  ///「30 秒后自动同步」在后面跑。失败档位同样归零，下次开启从
  /// 最短等待开始，而不是继承半年前那次失败留下的 600 秒。
  void stopAutoSync() {
    _autoTimer?.cancel();
    _autoTimer = null;
    _autoMinutes = 0;
    _retryTimer?.cancel();
    _retryTimer = null;
    _retryCount = 0;
    _emit();
  }

  /// 自动同步的一轮：跑 WebDAV 同步，失败静默记日志，不打扰用户。
  ///
  /// 用 [busy] 互斥避免「定时器到点时手动同步还在跑」造成双开。
  /// 失败时按退避档位安排一次补试，不让用户干等
  /// 下一个周期（最长可能是 4 小时）。
  Future<void> _autoRun() async {
    if (_disposed || busy || hosting) return;
    final bool ok = await _runAutoAttempt();
    if (ok) {
      _resetRetry();
      return;
    }
    _scheduleRetry();
  }

  /// 跑一次自动同步，返回是否成功。同步前先在本机留一份全量快照。
  Future<bool> _runAutoAttempt() async {
    try {
      await _snapshotLocal();
      final SyncTransport Function()? factory = autoTransportFactory;
      if (factory != null) {
        // 测试注入的假通道：直接走 runWith，不必开真连接。
        await runWith(factory());
      } else {
        await syncWebDav();
      }
      return lastError == null;
    } on Object catch (e) {
      AppLog.w('SyncStore', 'auto sync failed: $e');
      return false;
    }
  }

  /// 同步前把当前本地数据写一份快照。失败只记日志，不挡同步。
  Future<void> _snapshotLocal() async {
    try {
      await SyncBackupStore.instance.snapshot(await SyncService.readLocal());
    } on Object catch (e) {
      AppLog.w('SyncStore', 'snapshot before sync failed: $e');
    }
  }

  /// 按失败次数挑一个退避档位，安排下一次自动同步。
  void _scheduleRetry() {
    if (_disposed || _autoTimer == null) return;
    _retryTimer?.cancel();
    if (_retryCount < _retryBackoff.length) {
      _retryCount++;
    }
    final int idx = _retryCount.clamp(1, _retryBackoff.length) - 1;
    final int secs = _retryBackoff[idx];
    // 界面倒计时按逻辑档位走，测试里缩放只影响定时器真正触发的时间。
    _retryAt = DateTime.now().add(Duration(seconds: secs));
    final Duration delay = overrideRetryDelay ?? Duration(seconds: secs);
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      _trackAutoRun();
    });
    _emit();
  }

  /// 连续成功三次后重置退避档位，下次失败还从最短的等待开始。
  void _resetRetry() {
    if (_retryCount == 0) {
      _retryTimer?.cancel();
      _retryTimer = null;
      return;
    }
    _retryCount--;
    if (_retryCount <= 0) {
      _retryCount = 0;
      _retryTimer?.cancel();
      _retryTimer = null;
      _emit();
    }
  }

  /// 本机是否已开启局域网主机模式。
  bool get hostingRunning => _host?.running ?? false;

  String get hostingAddress => _host?.address ?? '';

  void _emit() {
    if (_disposed) return;
    notifyListeners();
  }

  // ---------------------------------------------------------------- 配置

  void load() {
    webdavUrl = _settings.syncWebDavUrl;
    webdavUser = _settings.syncWebDavUser;
    webdavPass = _settings.syncWebDavPass;
    webdavPath = _settings.syncWebDavPath;
    lanHost = _settings.syncLanHost;
    lanPort = _settings.syncLanPort;
    deviceName = _settings.syncDeviceName;
    final int at = _settings.syncLastAt;
    lastSyncAt = at > 0 ? DateTime.fromMillisecondsSinceEpoch(at) : null;
    _emit();
  }

  /// 首次使用时给一个能认出来的名字，免得两台设备都叫 "CMSPlayer"。
  String get defaultDeviceName {
    final String suffix = PlatformInfo.isAndroid
        ? '安卓设备'
        : PlatformInfo.isIOS
            ? 'iOS 设备'
            : PlatformInfo.isWindows
                ? 'Windows'
                : PlatformInfo.isMacOS
                    ? 'Mac'
                    : PlatformInfo.isLinux
                        ? 'Linux'
                        : '设备';
    return '我的$suffix';
  }

  Future<void> saveWebDav({
    required String url,
    required String user,
    required String pass,
    required String path,
  }) async {
    webdavUrl = url.trim();
    webdavUser = user.trim();
    webdavPass = pass;
    webdavPath = path.trim().isEmpty ? K.defaultWebDavPath : path.trim();
    await _settings.setSyncWebDavUrl(webdavUrl);
    await _settings.setSyncWebDavUser(webdavUser);
    await _settings.setSyncWebDavPass(webdavPass);
    await _settings.setSyncWebDavPath(webdavPath);
    _emit();
  }

  Future<void> saveLanTarget(String host, int port) async {
    lanHost = host.trim();
    lanPort = port > 0 ? port : K.defaultLanPort;
    await _settings.setSyncLanHost(lanHost);
    await _settings.setSyncLanPort(lanPort);
    _emit();
  }

  Future<void> saveDeviceName(String name) async {
    deviceName = name.trim();
    await _settings.setSyncDeviceName(deviceName);
    // 主机正在跑时同步改掉，别的设备马上就能在发现列表里看到新名字。
    _host?.deviceName = deviceName;
    _emit();
  }

  // ---------------------------------------------------------------- 执行

  /// 同步前在本机留一份快照（成功返回文件路径，失败返回 null）。
  ///
  /// 自动同步走 [_snapshotLocal]；手动同步也从这里走一份，
  /// 区别只是手动同步失败会抛给用户看，不静默。
  Future<String?> snapshotBeforeSync() async {
    final SyncPayload local = await SyncService.readLocal();
    return SyncBackupStore.instance.snapshot(local);
  }

  /// 从指定快照恢复，返回是否成功（成功时各 Store 会重新读盘）。
  Future<bool> restoreBackup(SyncBackupInfo info) async {
    return _restoreBackupFile(info.file);
  }

  /// 从最近一次快照恢复（不指定文件时用）。
  Future<bool> restoreLatestBackup() async {
    final List<File> files = await SyncBackupStore.instance.list();
    if (files.isEmpty) {
      lastError = '没有可恢复的快照';
      _emit();
      return false;
    }
    return _restoreBackupFile(files.first);
  }

  Future<bool> _restoreBackupFile(File file) async {
    final SyncPayload? payload =
        await SyncBackupStore.instance.restore(file);
    if (payload == null) {
      lastError = '快照读取失败';
      _emit();
      return false;
    }
    await SyncService.writeLocal(payload);
    await _reload();
    lastError = null;
    lastMessage = '已恢复到 ${file.path} 前的状态';
    _emit();
    return true;
  }

  /// 最近几次快照的信息，界面列出可恢复的时间点。
  Future<List<SyncBackupInfo>> listBackups() async {
    final List<File> files = await SyncBackupStore.instance.list();
    return <SyncBackupInfo>[
      for (final File f in files) SyncBackupInfo(path: f.path, file: f)
    ];
  }

  WebDavTransport webDavTransport() => WebDavTransport(
        baseUrl: webdavUrl,
        username: webdavUser,
        password: webdavPass,
        remotePath: webdavPath,
      );

  Future<void> testWebDav() async {
    final WebDavTransport t = webDavTransport();
    try {
      busy = true;
      lastError = null;
      _emit();
      await t.test();
      lastMessage = '连接成功，可以同步';
    } on Object catch (e) {
      lastError = _reason(e);
    } finally {
      t.close();
      busy = false;
      _emit();
    }
  }

  Future<void> syncWebDav() async {
    final WebDavTransport t = webDavTransport();
    await runWith(t);
  }

  Future<void> syncLan() async {
    if (lanHost.trim().isEmpty) {
      lastError = '还没填写对方的地址';
      _emit();
      return;
    }
    // 配对码优先用发现应答里带回来的那份，找不到才让用户手填。
    final String host = lanHost.trim();
    final String code = _pairCodeForPeer(host, lanPort);
    final LanClient Function(String, int, String) factory =
        lanClientFactory ?? _defaultLanClient;
    await runWith(factory(host, lanPort, code));
  }

  static LanClient _defaultLanClient(String host, int port, String code) =>
      LanClient(host: host, port: port, pairCode: code);

  /// 查一个对端(host, port)对应的配对码。
  String _pairCodeForPeer(String host, int port) {
    for (final LanPeer p in peers) {
      if (p.ip == host && p.port == port) return p.pairCode;
    }
    return lanPairCodeInput;
  }

  /// 用户手填的配对码（主机不响应发现、或发现没带上码时用）。
  String lanPairCodeInput = '';

  Future<void> saveLanPairCode(String code) async {
    lanPairCodeInput = code.trim();
    _emit();
  }

  /// 用给定通道跑一次同步（测试注入点）。
  ///
  /// 生产代码由 syncWebDav / syncLan 构造真实通道；测试传入假通道，
  /// 即可覆盖状态流转、失败提示与同步后的 Store 重载。
  Future<void> runWith(SyncTransport transport) async {
    busy = true;
    lastError = null;
    lastMessage = null;
    transportLabel = transport.label;
    _emit();
    try {
      // 手动同步同样先留一份快照：用户点了「同步」却发现收藏没了，
      // 多数是因为远端那份本身就是旧的，合并逻辑只是照实办事。
      await _snapshotLocal();
      final SyncOutcome outcome = await SyncService.run(
        transport,
        onProgress: _setPhase,
      );
      await _reload();
      final int at = DateTime.now().millisecondsSinceEpoch;
      lastSyncAt = DateTime.fromMillisecondsSinceEpoch(at);
      await _settings.setSyncLastAt(at);
      final String counts =
          '记录 ${outcome.diff.history} · 收藏 ${outcome.diff.favorites} · '
          '源 ${outcome.diff.sources}';
      lastMessage = outcome.diff.isEmpty
          ? '已是最新（$counts）'
          : '${outcome.diff.summary}（$counts）';
    } on Object catch (e) {
      lastError = _reason(e);
    } finally {
      phase = null;
      transportLabel = '';
      transport.close();
      busy = false;
      _emit();
    }
  }

  void _setPhase(SyncPhase p) {
    if (_disposed) return;
    if (phase == p) return;
    phase = p;
    _emit();
  }

  /// 启动时的静默同步。
  ///
  /// 和自动同步的区别是：**不看开关**。用户在别的设备上配好了 WebDAV，
  /// 回到这台机器登录同一个网盘账号就该看到那边的收藏 —— 这个预期
  /// 不该要求用户先记得打开「自动同步」开关。
  ///
  /// 静默的含义：失败不弹错、不改 lastError/lastMessage、更不打断启动。
  /// 只在真的有变化时留一条 lastMessage，用户下次打开同步页能看到。
  Future<void> silentSyncOnStart() async {
    final String url = webdavUrl.trim();
    if (url.isEmpty) return;
    if (_disposed || busy || hosting) return;
    try {
      // 与 _runAutoAttempt 一致：测试注入的假通道优先，否则构造真的 WebDAV。
      final SyncTransport Function()? factory = autoTransportFactory;
      final SyncTransport t = factory != null ? factory() : webDavTransport();
      final SyncOutcome outcome;
      transportLabel = t.label;
      try {
        await _snapshotLocal();
        outcome = await SyncService.run(
          t,
          onProgress: (SyncPhase p) {
            // 静默同步不打扰界面：只在真正在动本地数据时才更新 phase，
            // 避免用户打开同步页时看到一次他没触发的同步在转圈。
            if (p == SyncPhase.writingLocal) _setPhase(p);
          },
        );
      } finally {
        t.close();
      }
      await _reload();
      final int at = DateTime.now().millisecondsSinceEpoch;
      lastSyncAt = DateTime.fromMillisecondsSinceEpoch(at);
      await _settings.setSyncLastAt(at);
      if (!outcome.diff.isEmpty) {
        phase = null;
        lastMessage =
            '启动时已同步：${outcome.diff.summary}';
        _emit();
      } else {
        phase = null;
      }
    } on Object catch (e) {
      // 启动路径上绝不抛：网络不通是常态，记一行日志就够。
      phase = null;
      AppLog.d('SyncStore', 'silent sync on start skipped: $e');
    }
  }

  /// 同步完成后让三个 Store 重新读盘，界面才会跟着变。
  Future<void> _reload() async {
    await _history.load();
    await _favorites.load();
    await _sources.load();
  }

  // ---------------------------------------------------------------- 局域网主机

  Future<void> startHost() async {
    if (hosting) return;
    // 每次开启主机都换一个新码：上次同步过的设备要重连一次，
    // 但这比"永远同一个码"安全 —— 后者的话码一旦泄露就永久有效。
    final String code = LanHost.generatePairCode();
    final LanHost host = LanHost(
      provider: SyncService.readLocal,
      applier: _applyRemote,
      port: lanPort,
      deviceName: deviceName.isEmpty ? defaultDeviceName : deviceName,
      pairCode: code,
    );
    try {
      busy = true;
      lastError = null;
      _emit();
      await host.start();
      _host = host;
      hosting = true;
      lanPairCode = code;
      lastMessage = '已开启，其他设备连接 ${host.address}，配对码 $code';
    } on Object catch (e) {
      lanPairCode = '';
      lastError = _reason(e);
      await host.stop();
    } finally {
      busy = false;
      _emit();
    }
  }

  Future<void> stopHost() async {
    final LanHost? host = _host;
    _host = null;
    hosting = false;
    lanPairCode = ''; // 码跟着主机一起失效
    await host?.stop();
    _emit();
  }

  /// 处理对端推来的数据包：合进本地、落盘、刷新界面，然后把合并结果回传。
  Future<SyncPayload> _applyRemote(SyncPayload incoming) async {
    final SyncPayload local = await SyncService.readLocal();
    final SyncPayload merged = SyncMerger.merge(local, incoming);
    await SyncService.writeLocal(merged);
    await _reload();
    _emit();
    return merged;
  }

  Future<void> discover() async {
    if (discovering) return;
    discovering = true;
    lastError = null;
    _emit();
    try {
      peers = await LanClient.discover();
      if (peers.isEmpty) {
        lastMessage = '没找到主机。请确认两台设备在同一网络，'
            '且对方已在设置里开启「局域网主机」。';
      }
    } on Object catch (e) {
      lastError = _reason(e);
    } finally {
      discovering = false;
      _emit();
    }
  }

  void pickPeer(LanPeer peer) {
    lanHost = peer.ip;
    lanPort = peer.port;
    _emit();
  }

  /// 选中一个对端，同时把它的配对码带进输入框。
  ///
  /// 界面上用户看到的是"配对码 123456"而不是又一个空文本框：
  /// 自动发现已经拿到了码，不要让用户以为还得自己输一遍。
  void pickPeerWithCode(LanPeer peer) {
    lanHost = peer.ip;
    lanPort = peer.port;
    lanPairCodeInput = peer.pairCode;
    _emit();
  }

  // ---------------------------------------------------------------- 其他

  /// 同步失败的原因。[SyncException] 自带中文说明，
  /// 其余异常截断成一行，别把堆栈甩到界面上。
  static String _reason(Object e) {
    if (e is SyncException) return e.message;
    final String text = e.toString();
    return text.length > 120 ? '${text.substring(0, 120)}…' : text;
  }

  /// 写操作出错时记录日志，便于事后从日志里翻。
  void logError(String where, Object e) =>
      AppLog.e('SyncStore', '$where failed: $e');

  @override
  void dispose() {
    _disposed = true;
    _host?.stop();
    _autoTimer?.cancel();
    _autoTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    super.dispose();
  }
}

/// 一份快照的可读信息。时间戳从文件名里解出来，不必真的读文件。
class SyncBackupInfo {
  const SyncBackupInfo({required this.path, required this.file});

  final String path;
  final File file;

  /// 快照时刻；文件名解析失败时返回 0，调用方据此回落到文件路径。
  DateTime get at {
    final String stem = path.split('/').last.replaceFirst('.json', '');
    final String raw = stem.startsWith('sync_') ? stem.substring(5) : stem;
    final int? ms = int.tryParse(raw, radix: 36);
    return ms != null
        ? DateTime.fromMillisecondsSinceEpoch(ms)
        : DateTime.fromMillisecondsSinceEpoch(0);
  }

  String get label {
    final DateTime t = at;
    if (t.millisecondsSinceEpoch == 0) return path;
    String pad(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${pad(t.month)}-${pad(t.day)} '
        '${pad(t.hour)}:${pad(t.minute)}';
  }
}
