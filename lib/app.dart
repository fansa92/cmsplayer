import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'core/constants.dart';
import 'core/storage/settings_store.dart';
import 'core/storage/show_marks_store.dart';
import 'core/theme/app_theme.dart';
import 'state/app_state.dart';
import 'state/browse_store.dart';
import 'state/favorites_store.dart';
import 'state/history_store.dart';
import 'state/home_store.dart';
import 'state/queue_store.dart';
import 'state/rank_store.dart';
import 'state/search_store.dart';
import 'state/source_health_store.dart';
import 'state/source_store.dart';
import 'state/subscription_store.dart';
import 'state/sync_store.dart';
import 'state/watch_stats_store.dart';
import 'ui/shell/app_shell.dart';

/// 应用根组件：负责依赖注入与主题切换。
class CmsPlayerApp extends StatefulWidget {
  const CmsPlayerApp({super.key, required this.settings});

  final SettingsStore settings;

  @override
  State<CmsPlayerApp> createState() => _CmsPlayerAppState();
}

class _CmsPlayerAppState extends State<CmsPlayerApp> {
  late final AppState _appState = AppState(widget.settings);
  late final SourceStore _sourceStore = SourceStore(widget.settings);
  late final BrowseStore _browseStore = BrowseStore();

  /// 首页网格上方的三个横排板块。
  late final HomeStore _homeStore = HomeStore();
  late final SearchStore _searchStore = SearchStore();
  late final FavoritesStore _favoritesStore = FavoritesStore();
  late final HistoryStore _historyStore = HistoryStore();

  /// 榜单页是独立 push 的路由，但状态放在这里：来回进出不重复拉取，
  /// 排序选择也能保留。
  late final RankStore _rankStore = RankStore();

  /// 播放队列：手动加入的下一批要看的片子，详情页 / 收藏 / 历史都能往里加，
  /// 播放器在「自动下一集」时优先消费它。跨页面共享，故挂在根上。
  late final QueueStore _queueStore = QueueStore();

  /// 订阅：一个地址维护一批源，构造时要往 [SourceStore] 里并源。
  late final SubscriptionStore _subscriptionStore =
      SubscriptionStore(_sourceStore);

  /// 同步。依赖上面三个 Store —— [SyncStore] 的构造参数就是它们。
  ///
  /// `late final` 是惰性初始化的，首次访问时才构造，所以这里引用前面的
  /// 字段不会踩到初始化顺序问题。
  late final SyncStore _syncStore = SyncStore(
    widget.settings,
    _historyStore,
    _favoritesStore,
    _sourceStore,
  );

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    await _sourceStore.load();
    await _subscriptionStore.load();
    // 订阅保鲜：太久没拉过的在后台补一轮，不挡启动。
    unawaited(_subscriptionStore.refreshStale());
    await _favoritesStore.load();
    await _historyStore.load();
    // 播放队列：开机把上次的队列读回来，跨 App 重启保留。
    await _queueStore.load();
    // 片头片尾标记：播放器读它是同步的，启动时先加载好。
    await ShowMarksStore.instance.ensureLoaded();
    // 观看统计与源测速结果：文件都很小，一起读完，省得进页面时再等。
    await WatchStatsStore.instance.ensureLoaded();
    await SourceHealthStore.instance.ensureLoaded();
    // 同步配置只是读几个字符串，不值得塞进上面的 await 链里拖慢启动；
    // 但要保证同步页第一次打开时它已经就绪。
    _syncStore.load();
    // 启动同步：一次静默拉取 + 恢复上次的自动同步定时器。
    // 必须是 unawaited：网络慢的话不能拖着首屏不出来。
    unawaited(_syncOnStart());
  }

  /// 按上次保存的开关与间隔恢复自动同步。地址为空时 [SyncStore] 自己会拒绝。
  ///
  /// 走 [SyncStore.resumeAutoSync] 而不是 startAutoSync：启动流程是用户
  /// 没留意的静默流程，只有本地数据已经过期（超过间隔三分之一）才值得
  /// 立刻补一次，否则只挂定时器等下一个周期。用户主动开开关时才立即同步。
  Future<void> _resumeAutoSync() async {
    final AppState app = _appState;
    final int minutes = app.autoSyncIntervalMinutes;
    if (!app.autoSyncEnabled || minutes <= 0) return;
    await _syncStore.resumeAutoSync(intervalMinutes: minutes);
  }

  /// 启动时的静默同步。
  ///
  /// 与 [_resumeAutoSync] 是两个独立关注点，都可能各自跑一次：
  ///  * 静默同步：让「在别的设备配好网盘、回到本机就看到数据」成立，
  ///    不看自动同步开关；
  ///  * 自动同步恢复：把上次开着的定时器接着挂上。
  ///
  /// 开关没开时 [_resumeAutoSync] 直接返回，只跑静默那一次；
  /// 开关开着时 [_resumeAutoSync] 内部会判数据是否过期再决定补不补，
  /// 所以最多也就两次，且都在后台，不挡首屏。
  Future<void> _syncOnStart() async {
    // 静默同步放在最前：它不看开关，是「刚配好就该看到」的兜底。
    unawaited(_syncStore.silentSyncOnStart());
    if (_appState.autoSyncEnabled && _appState.autoSyncIntervalMinutes > 0) {
      await _resumeAutoSync();
    }
  }

  @override
  void dispose() {
    _appState.dispose();
    _sourceStore.dispose();
    _subscriptionStore.dispose();
    _browseStore.dispose();
    _homeStore.dispose();
    _searchStore.dispose();
    _favoritesStore.dispose();
    _historyStore.dispose();
    _queueStore.dispose();
    _syncStore.dispose();
    _rankStore.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: _appState),
        ChangeNotifierProvider<SourceStore>.value(value: _sourceStore),
        ChangeNotifierProvider<SubscriptionStore>.value(value: _subscriptionStore),
        ChangeNotifierProvider<BrowseStore>.value(value: _browseStore),
        ChangeNotifierProvider<HomeStore>.value(value: _homeStore),
        ChangeNotifierProvider<SearchStore>.value(value: _searchStore),
        ChangeNotifierProvider<FavoritesStore>.value(value: _favoritesStore),
        ChangeNotifierProvider<HistoryStore>.value(value: _historyStore),
        ChangeNotifierProvider<QueueStore>.value(value: _queueStore),
        ChangeNotifierProvider<SyncStore>.value(value: _syncStore),
        ChangeNotifierProvider<RankStore>.value(value: _rankStore),
      ],
      child: Consumer<AppState>(
        builder: (BuildContext context, AppState app, _) {
          return MaterialApp(
            title: K.appNameCn,
            debugShowCheckedModeBanner: false,
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: app.themeMode,
            home: const AppShell(),
          );
        },
      ),
    );
  }
}
