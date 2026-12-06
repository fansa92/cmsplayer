/// 全局常量。
class K {
  K._();

  static const String appName = 'CMSPlayer';
  static const String appNameCn = 'CMS 播放器';
  static const String appVersion = '1.0.7';

  // ---------------- 更新检查 ----------------
  /// 仓库地址。应用内更新检查直接打 GitHub 的公开 API，不需要 token。
  static const String repoOwner = 'fansa92';
  static const String repoName = 'cmsplayer';

  /// 最新发行版接口。
  static const String releaseLatestApi =
      'https://api.github.com/repos/$repoOwner/$repoName/releases/latest';

  /// 发行版列表页（API 不可用时给用户一个可手动打开的地址）。
  static const String releasesPage =
      'https://github.com/$repoOwner/$repoName/releases';

  // ---------------- 网络 ----------------
  static const Duration connectTimeout = Duration(seconds: 10);
  static const Duration requestTimeout = Duration(seconds: 20);

  /// 列表默认每页条数。
  static const int defaultPageSize = 20;

  /// 通用浏览器 UA。部分资源站会拒绝非浏览器请求。
  static const String defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  // ---------------- 缓存 ----------------
  /// 列表 / 分类内存缓存有效期。
  static const Duration listCacheTtl = Duration(minutes: 10);
  static const int maxCacheEntries = 120;

  // ---------------- 播放 ----------------
  static const List<double> playRates = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
    3.0
  ];

  /// 少于该时长不写入续播进度，避免"秒进秒出"污染记录。
  static const Duration minResumeSource = Duration(seconds: 20);

  /// 播放进度达到总时长的该比例即视为"已看完"。
  static const double finishRatio = 0.95;

  /// 进度落后超过该值才在开播时跳转续播（避免误跳）。
  static const Duration resumeSeekThreshold = Duration(seconds: 10);

  /// 控制栏自动隐藏延时。
  static const Duration controlsHideDelay = Duration(seconds: 4);

  /// 开播兜底超时：超过该时长仍没收到 playing / duration，
  /// 也强制收起"正在准备"转圈，把播放按钮还给用户。
  static const Duration startupTimeout = Duration(seconds: 20);

  /// 播放记录写盘节流间隔。
  static const Duration historyThrottle = Duration(seconds: 8);

  /// 双击画面左右区域时快进 / 快退的步长。
  static const Duration doubleTapStep = Duration(seconds: 10);

  /// 长按画面时的临时倍速。
  static const double burstRate = 2.0;

  /// 定时关闭的可选时长（分钟）。
  static const List<int> sleepMinutes = <int>[15, 30, 45, 60];

  // ---------------- 播放降级 ----------------

  /// 播放失败时最多跨源切换几次。
  ///
  /// 跨源切换会换整部影片的来源，每次都要重新搜一轮，站多了会很慢；
  /// 而且切得越多越容易偏离用户原本想看的那部片子，所以要卡住。
  static const int maxCrossSourceFallbacks = 2;

  /// 降级提示在界面上停留的时长。
  static const Duration fallbackNoticeDuration = Duration(seconds: 4);

  /// 播放中缓冲卡死超过该时长就原地重试当前地址。
  ///
  /// 网络挂起时 mpv 可能一直不报 error，只有 buffering 常亮；
  /// 没有这道兜底，中央转圈会永远转下去。
  static const Duration stallTimeout = Duration(seconds: 15);

  /// 桌面迷你窗的初始尺寸。
  static const double miniWindowWidth = 420;
  static const double miniWindowHeight = 236;

  // ---------------- 观看统计 ----------------
  /// 累计多少毫秒算「一段」观看时长，攒够才落一次盘。
  ///
  /// 播放进度流每秒会跳好几次，每跳都写文件既费 IO 又会让
  /// shared_preferences 式的整文件写放大约百倍。30 秒一段也意味着
  /// 进程被强杀时最多丢半分钟的统计。
  static const int watchFlushMs = 30000;

  /// 两次进度之间超过这个跨度就不计入观看时长 —— 那是拖动进度条、
  /// 卡顿重连或者自动跳集，属于「跳过去」而不是「看过去」。
  static const int watchMaxTickJumpMs = 15000;

  /// 统计保留天数。再往前的按天数据会被自动裁掉。
  static const int watchStatsKeepDays = 120;

  // ---------------- 存储 ----------------
  static const String boxSources = 'sources.json';
  static const String boxFavorites = 'favorites.json';
  static const String boxHistory = 'history.json';
  static const String boxSearches = 'searches.json';
  static const String boxSyncTombstones = 'sync_tombstones.json';

  /// 资源站测速结果。
  static const String boxSourceHealth = 'source_health.json';

  /// 观看时长统计（按天 + 片名 + 来源汇总）。
  static const String boxWatchStats = 'watch_stats.json';

  /// 按片名记住的片头片尾秒数。独立于播放记录：换源、清历史都还在。
  static const String boxShowMarks = 'show_marks.json';

  /// 订阅（一个地址拉一批源）。
  static const String boxSubscriptions = 'subscriptions.json';

  /// 播放队列（手动加入的下一批要看的片子）。
  static const String boxQueue = 'queue.json';

  /// 播放队列最多保留条数，超出按加入时间裁掉最旧的。
  static const int queueMaxEntries = 100;

  static const String prefThemeMode = 'theme_mode';
  static const String prefActiveSource = 'active_source_id';
  static const String prefDefaultRate = 'default_rate';
  static const String prefAutoNext = 'auto_next_episode';
  static const String prefResume = 'resume_playback';
  static const String prefKeepScreenOn = 'keep_screen_on';
  static const String prefMultiSourceSearch = 'multi_source_search';
  static const String prefShowControlsOnStart = 'show_controls_on_start';
  static const String prefHardwareDecode = 'hardware_decode';
  static const String prefEpisodeOrder = 'episode_order';
  static const String prefAutoSkipIntro = 'auto_skip_intro';
  static const String prefAutoSkipOutro = 'auto_skip_outro';
  static const String prefRememberSkipMarks = 'remember_skip_marks';
  static const String prefImageCacheBytes = 'image_cache_bytes';
  static const String prefExactSearch = 'exact_search';
  static const String prefLastRate = 'last_rate';
  static const String prefLastFit = 'last_fit';

  /// 截图保存目录与字节上限（自动清掉最旧的）。
  static const String prefScreenshotMaxBytes = 'screenshot_max_bytes';

  /// 定时自动同步：开关 + 间隔（分钟），0 表示关闭。
  static const String prefAutoSyncEnabled = 'auto_sync_enabled';
  static const String prefAutoSyncIntervalMinutes = 'auto_sync_interval_minutes';

  // ---------------- 桌面窗口 ----------------
  /// 关闭窗口时收进托盘（默认开）。
  static const String prefCloseToTray = 'close_to_tray';

  /// 上次退出时的窗口位置与尺寸，格式 `left,top,width,height`。
  static const String prefWindowBounds = 'window_bounds';

  // ---------------- 订阅 ----------------
  /// 启动时自动刷新订阅的最小间隔：比这更新的就不重复拉。
  static const Duration subscriptionAutoRefresh = Duration(hours: 12);

  // ---------------- 同步 ----------------
  static const Duration syncTimeout = Duration(seconds: 25);

  /// 远端文件路径。挂在根目录下很容易撞上别人的文件，所以默认收进子目录。
  static const String defaultWebDavPath = '/cmsplayer/sync.json';

  /// 局域网同步端口与设备发现端口。
  static const int defaultLanPort = 8765;
  static const int lanDiscoveryPort = 9877;

  /// 截图目录的字节上限默认值（2 GB，超了自动清掉最旧的一张）。
  static const int defaultScreenshotMaxBytes = 2 * 1024 * 1024 * 1024;

  /// 自动同步间隔的可选值（分钟）。
  static const List<int> autoSyncIntervals = <int>[5, 15, 30, 60, 240];

  static const String prefWebDavUrl = 'sync_webdav_url';
  static const String prefWebDavUser = 'sync_webdav_user';
  static const String prefWebDavPass = 'sync_webdav_pass';
  static const String prefWebDavPath = 'sync_webdav_path';
  static const String prefLanHost = 'sync_lan_host';
  static const String prefLanPort = 'sync_lan_port';
  static const String prefLastSyncAt = 'sync_last_at';
  static const String prefDeviceName = 'sync_device_name';

  // ---------------- 列表 / 详情页 ----------------
  static const List<int> pageSizes = <int>[12, 20, 24, 30, 36, 48];
  static const int defaultGridCrossAxisMobile = 3;
  static const int defaultGridCrossAxisDesktop = 6;

  /// 收藏更新检查的最小间隔。进收藏页都会尝试检查一次，靠它限频。
  static const Duration favoriteCheckInterval = Duration(hours: 6);

  /// 分类筛选项：排序方式（macCMS 的 `by` 参数）。
  static const Map<String, String> sortOptions = <String, String>{
    'time': '最新更新',
    'hits': '最多播放',
    'score': '最高评分',
    'input': '最多推荐',
  };

  /// 分类筛选项：年代（macCMS 的 `year` 参数）。
  static const List<String> yearOptions = <String>[
    '2026',
    '2025',
    '2024',
    '2023',
    '2022',
    '2021',
    '2020',
    '2019',
    '2018',
    '2017',
    '2016',
    '2015',
    '2014',
    '2013',
    '2012',
    '2011',
    '2010',
    '2000-2009',
    '1990-1999',
    '更早',
  ];

  /// 分类筛选项：地区（macCMS 的 `area` 参数）。
  static const List<String> areaOptions = <String>[
    '大陆',
    '香港',
    '台湾',
    '美国',
    '韩国',
    '日本',
    '泰国',
    '印度',
    '英国',
    '法国',
    '德国',
    '西班牙',
    '意大利',
    '其他',
  ];

  /// 内置示例源。仅用于首次启动演示，用户可自行增删。
  static const List<Map<String, String>> builtinSources = <Map<String, String>>[
    <String, String>{
      'name': '海外看（示例）',
      'api': 'https://haiwaikan.com/api.php/provide/vod/',
      'note': '示例源，可能需要代理，可能随时失效',
    },
  ];

  /// 官方源列表（json 数组，元素包含 name / api / note）。
  static const String officialSourceListUrl =
      'https://raw.githubusercontent.com/cms-player/vod-source/main/source.json';
}
