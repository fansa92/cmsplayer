import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants.dart';
import '../logger.dart';

/// 轻量设置存储（SharedPreferences）。
///
/// 初始化失败时会退化为"全部使用默认值"，保证应用在任何环境都能启动。
class SettingsStore {
  SharedPreferences? _prefs;

  Future<void> init() async {
    try {
      _prefs = await SharedPreferences.getInstance();
    } on Object catch (e, s) {
      AppLog.e('SettingsStore', 'init failed: $e', s);
      _prefs = null;
    }
  }

  bool get _ok => _prefs != null;

  // ---------------- 外观 ----------------
  ThemeMode get themeMode {
    final int raw = _prefs?.getInt(K.prefThemeMode) ?? 0;
    switch (raw) {
      case 1:
        return ThemeMode.light;
      case 2:
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    final int raw = switch (mode) {
      ThemeMode.light => 1,
      ThemeMode.dark => 2,
      ThemeMode.system => 0,
    };
    await _prefs?.setInt(K.prefThemeMode, raw);
  }

  // ---------------- 桌面窗口 ----------------
  /// 关闭窗口时收进托盘。桌面端默认开，移动端用不到这个值。
  bool get closeToTray => _prefs?.getBool(K.prefCloseToTray) ?? true;

  Future<void> setCloseToTray(bool v) async {
    await _prefs?.setBool(K.prefCloseToTray, v);
  }

  /// 上次退出时的窗口位置与尺寸；没记过或数据不合理时返回 null。
  Rect? get windowBounds {
    final List<String> parts =
        (_prefs?.getString(K.prefWindowBounds) ?? '').split(',');
    if (parts.length != 4) return null;
    final List<double?> nums =
        parts.map((String e) => double.tryParse(e.trim())).toList();
    if (nums.any((double? v) => v == null)) return null;
    final Rect rect =
        Rect.fromLTWH(nums[0]!, nums[1]!, nums[2]!, nums[3]!);
    // 比最小窗口还小、或者跑到屏幕外很远的位置，都当作没记过：
    // 显示器拔掉之后，旧坐标可能落在不存在的区域上。
    if (rect.width < 480 || rect.height < 360) return null;
    if (rect.left < -10000 || rect.top < -10000) return null;
    return rect;
  }

  Future<void> setWindowBounds(Rect rect) async {
    await _prefs?.setString(
      K.prefWindowBounds,
      '${rect.left.round()},${rect.top.round()},'
      '${rect.width.round()},${rect.height.round()}',
    );
  }

  // ---------------- 源 ----------------
  String get activeSourceId => _prefs?.getString(K.prefActiveSource) ?? '';

  Future<void> setActiveSourceId(String id) async {
    await _prefs?.setString(K.prefActiveSource, id);
  }

  // ---------------- 播放 ----------------
  double get defaultRate {
    final double v = _prefs?.getDouble(K.prefDefaultRate) ?? 1.0;
    return v <= 0 ? 1.0 : v;
  }

  Future<void> setDefaultRate(double v) async {
    await _prefs?.setDouble(K.prefDefaultRate, v);
  }

  /// 上次播放用的倍速。0 表示还没记过，回落到 [defaultRate]。
  double get lastRate {
    final double v = _prefs?.getDouble(K.prefLastRate) ?? 0;
    return v > 0 ? v : 0;
  }

  Future<void> setLastRate(double v) async {
    await _prefs?.setDouble(K.prefLastRate, v);
  }

  /// 上次播放用的画面比例：`contain` / `cover` / `fill`。
  String get lastFit => _prefs?.getString(K.prefLastFit) ?? '';

  Future<void> setLastFit(String v) async {
    await _prefs?.setString(K.prefLastFit, v);
  }

  bool get autoNextEpisode => _prefs?.getBool(K.prefAutoNext) ?? true;

  Future<void> setAutoNextEpisode(bool v) async {
    await _prefs?.setBool(K.prefAutoNext, v);
  }

  /// 播放失败、同源线路都试过后，是否自动到其它资源站找同一部片。
  /// 默认关：换站会换掉片源版本，进度也记到新站名下。
  bool get autoSwitchSource =>
      _prefs?.getBool(K.prefAutoSwitchSource) ?? false;

  Future<void> setAutoSwitchSource(bool v) async {
    await _prefs?.setBool(K.prefAutoSwitchSource, v);
  }

  bool get resumePlayback => _prefs?.getBool(K.prefResume) ?? true;

  Future<void> setResumePlayback(bool v) async {
    await _prefs?.setBool(K.prefResume, v);
  }

  bool get keepScreenOn => _prefs?.getBool(K.prefKeepScreenOn) ?? true;

  Future<void> setKeepScreenOn(bool v) async {
    await _prefs?.setBool(K.prefKeepScreenOn, v);
  }

  bool get showControlsOnStart =>
      _prefs?.getBool(K.prefShowControlsOnStart) ?? true;

  Future<void> setShowControlsOnStart(bool v) async {
    await _prefs?.setBool(K.prefShowControlsOnStart, v);
  }

  bool get hardwareDecode => _prefs?.getBool(K.prefHardwareDecode) ?? true;

  Future<void> setHardwareDecode(bool v) async {
    await _prefs?.setBool(K.prefHardwareDecode, v);
  }

  /// 用 libass 渲染字幕（ASS 特效、字体、描边、定位才完整）。
  ///
  /// 关掉时字幕走 mpv 的默认渲染路径：SRT 这类纯文本字幕没问题，遇到
  /// ASS 特效字幕（字体、描边、定位）会糙很多。
  ///
  /// 开着 libass 效果完整，代价是原生库体积增大。
  bool get libassSubtitles =>
      _prefs?.getBool(K.prefLibassSubtitles) ?? false;

  Future<void> setLibassSubtitles(bool v) async {
    await _prefs?.setBool(K.prefLibassSubtitles, v);
  }

  /// 无痕模式：播放不进历史记录、不计观看统计、不进同步。
  ///
  /// VOD 场景的真实用途不是「隐私浏览」而是**借号 / 公用设备**：在朋友
  /// 电脑上登了自己的号，看过的片不该留在对方的「继续观看」里；或者
  /// 一台机器几个人用，某次不想污染别人的推荐列表。
  ///
  /// 刻意做成即时开关而不是登录态：用户就想临时放一部片，不值得为它
  /// 切换账号。
  bool get incognito => _prefs?.getBool(K.prefIncognito) ?? false;

  Future<void> setIncognito(bool v) async {
    await _prefs?.setBool(K.prefIncognito, v);
  }

  /// 音频模式：只解码音频不渲染视频画面。
  ///
  /// VOD 场景的真实用途是**听剧** —— 通勤、做家务、睡前，人并不在看画面。
  /// 关掉视频输出后解码负担大降，发热和耗电都明显下来（一部 45 分钟
  /// 的片子省下的电量在手机上很可观），后台播放也不会因为抢渲染资源
  /// 被系统杀。
  ///
  /// 与「后台播放」是两件事：前者是省电，后者是锁屏后继续放。这里只做
  /// 前者。
  bool get audioOnly => _prefs?.getBool(K.prefAudioOnly) ?? false;

  Future<void> setAudioOnly(bool v) async {
    await _prefs?.setBool(K.prefAudioOnly, v);
  }

  /// 换集 / 换片时沿用上次选的音轨。
  ///
  /// 多语言片源（国 / 粤 / 英轨）每集都手切一遍很烦。
  ///
  /// 按「音轨标题」而非 id 记忆：id 是 mpv 按轨道顺序编的，同一部片在
  /// 不同资源站上轨道顺序往往不同。
  bool get rememberAudioTrack =>
      _prefs?.getBool(K.prefRememberAudioTrack) ?? true;

  Future<void> setRememberAudioTrack(bool v) async {
    await _prefs?.setBool(K.prefRememberAudioTrack, v);
  }

  /// 换集 / 换片时沿用上次选的字幕轨（含「关闭」）。
  ///
  /// 同上，按标题而非 id 记忆。
  bool get rememberSubtitle =>
      _prefs?.getBool(K.prefRememberSubtitle) ?? true;

  Future<void> setRememberSubtitle(bool v) async {
    await _prefs?.setBool(K.prefRememberSubtitle, v);
  }

  // ---------------- 上次选的音轨 / 字幕 ----------------
  //
  // 记标题而不是 media_kit 的轨道 id。id 是 mpv 按播放列表顺序编的，
  // 同一部片换个资源站顺序就可能变，按 id 记会张冠李戴；标题是容器里
  // 写的元数据，跨源稳定（缺失时 _audioLabel / _subtitleLabel 会退化成
  // 「音轨 N / 字幕 N」，那种情况下记忆本来就没意义，匹配不上就不用）。

  /// 上次用的音轨标题。空串表示还没记过或记的是「自动」。
  String get lastAudioTitle =>
      _prefs?.getString(K.prefLastAudioTitle) ?? '';

  Future<void> setLastAudioTitle(String v) async {
    await _prefs?.setString(K.prefLastAudioTitle, v);
  }

  /// 上次用的字幕标题。空串表示还没记过；'no' 表示上次主动关闭了字幕。
  String? get lastSubtitleTitle =>
      _prefs?.getString(K.prefLastSubtitleTitle);

  Future<void> setLastSubtitleTitle(String v) async {
    await _prefs?.setString(K.prefLastSubtitleTitle, v);
  }

  bool get multiSourceSearch =>
      _prefs?.getBool(K.prefMultiSourceSearch) ?? false;

  Future<void> setMultiSourceSearch(bool v) async {
    await _prefs?.setBool(K.prefMultiSourceSearch, v);
  }

  /// 搜索是否只保留片名完全一致的结果（默认关）。
  bool get exactSearch => _prefs?.getBool(K.prefExactSearch) ?? false;

  Future<void> setExactSearch(bool v) async {
    await _prefs?.setBool(K.prefExactSearch, v);
  }

  /// 选集列表是否倒序显示（默认正序）。
  bool get episodeOrderReverse => _prefs?.getBool(K.prefEpisodeOrder) ?? false;

  Future<void> setEpisodeOrderReverse(bool v) async {
    await _prefs?.setBool(K.prefEpisodeOrder, v);
  }

  /// 开播时自动跳过已标记的片头。
  bool get autoSkipIntro => _prefs?.getBool(K.prefAutoSkipIntro) ?? true;

  Future<void> setAutoSkipIntro(bool v) async {
    await _prefs?.setBool(K.prefAutoSkipIntro, v);
  }

  /// 播到已标记的片尾时直接进入下一集。
  bool get autoSkipOutro => _prefs?.getBool(K.prefAutoSkipOutro) ?? true;

  Future<void> setAutoSkipOutro(bool v) async {
    await _prefs?.setBool(K.prefAutoSkipOutro, v);
  }

  /// 按片名记住手动标的片头片尾（换源、清历史后仍然生效）。
  bool get rememberSkipMarks =>
      _prefs?.getBool(K.prefRememberSkipMarks) ?? true;

  Future<void> setRememberSkipMarks(bool v) async {
    await _prefs?.setBool(K.prefRememberSkipMarks, v);
  }

  // ---------------- 同步 ----------------
  //
  // WebDAV 密码按明文存在应用配置里。这个应用不联网上送任何用户数据，
  // 但本机被他人拿到就能读到 —— 设置页里如实写明了这一点，不假装加密。

  String get syncWebDavUrl => _prefs?.getString(K.prefWebDavUrl) ?? '';

  Future<void> setSyncWebDavUrl(String v) async {
    await _prefs?.setString(K.prefWebDavUrl, v);
  }

  String get syncWebDavUser => _prefs?.getString(K.prefWebDavUser) ?? '';

  Future<void> setSyncWebDavUser(String v) async {
    await _prefs?.setString(K.prefWebDavUser, v);
  }

  String get syncWebDavPass => _prefs?.getString(K.prefWebDavPass) ?? '';

  Future<void> setSyncWebDavPass(String v) async {
    await _prefs?.setString(K.prefWebDavPass, v);
  }

  String get syncWebDavPath {
    final String v = _prefs?.getString(K.prefWebDavPath) ?? '';
    return v.trim().isEmpty ? K.defaultWebDavPath : v.trim();
  }

  Future<void> setSyncWebDavPath(String v) async {
    await _prefs?.setString(K.prefWebDavPath, v);
  }

  String get syncLanHost => _prefs?.getString(K.prefLanHost) ?? '';

  Future<void> setSyncLanHost(String v) async {
    await _prefs?.setString(K.prefLanHost, v);
  }

  int get syncLanPort {
    final int v = _prefs?.getInt(K.prefLanPort) ?? 0;
    return v > 0 ? v : K.defaultLanPort;
  }

  Future<void> setSyncLanPort(int v) async {
    await _prefs?.setInt(K.prefLanPort, v);
  }

  /// 上次同步时刻（毫秒）。0 表示从没同步过。
  int get syncLastAt => _prefs?.getInt(K.prefLastSyncAt) ?? 0;

  Future<void> setSyncLastAt(int v) async {
    await _prefs?.setInt(K.prefLastSyncAt, v);
  }

  String get syncDeviceName => _prefs?.getString(K.prefDeviceName) ?? '';

  Future<void> setSyncDeviceName(String v) async {
    await _prefs?.setString(K.prefDeviceName, v);
  }

  /// 自动同步：开关 + 间隔（分钟）。间隔 0 表示关闭。
  ///
  /// 只有 WebDAV 地址非空时自动同步才有意义：局域网是对等主机模式，
  /// 「定时连对方拉」需要知道对方在不在，WebDAV 才是无状态、可定时打的目标。
  bool get autoSyncEnabled =>
      _prefs?.getBool(K.prefAutoSyncEnabled) ?? false;

  Future<void> setAutoSyncEnabled(bool v) async {
    await _prefs?.setBool(K.prefAutoSyncEnabled, v);
  }

  int get autoSyncIntervalMinutes {
    final int v = _prefs?.getInt(K.prefAutoSyncIntervalMinutes) ?? 0;
    return v > 0 ? v : 0;
  }

  Future<void> setAutoSyncIntervalMinutes(int v) async {
    await _prefs?.setInt(K.prefAutoSyncIntervalMinutes, v > 0 ? v : 0);
  }

  // ---------------- 截图 ----------------
  /// 截图目录的字节上限，超了自动清掉最旧的。0 表示用默认值。
  int get screenshotMaxBytes {
    final int v = _prefs?.getInt(K.prefScreenshotMaxBytes) ?? 0;
    return v > 0 ? v : K.defaultScreenshotMaxBytes;
  }

  Future<void> setScreenshotMaxBytes(int v) async {
    await _prefs?.setInt(K.prefScreenshotMaxBytes, v);
  }

  /// 设置是否真的落盘成功（用于"设置已保存"的提示）。
  bool get persisted => _ok;

  /// 备份用的一份设置快照。
  ///
  /// 刻意只收「用户偏好」这一类：WebDAV 地址、用户名、尤其是明文密码
  /// 一律不导出 —— 备份文件经常被丢到网盘或聊天窗口里，带上凭据等于泄露。
  Map<String, Object?> exportSnapshot() => <String, Object?>{
        'themeMode': themeMode.name,
        'activeSourceId': activeSourceId,
        'defaultRate': defaultRate,
        'autoNextEpisode': autoNextEpisode,
        'resumePlayback': resumePlayback,
        'keepScreenOn': keepScreenOn,
        'showControlsOnStart': showControlsOnStart,
        'hardwareDecode': hardwareDecode,
        'libassSubtitles': libassSubtitles,
        'multiSourceSearch': multiSourceSearch,
        'exactSearch': exactSearch,
        'closeToTray': closeToTray,
        'episodeOrderReverse': episodeOrderReverse,
        'autoSkipIntro': autoSkipIntro,
        'autoSkipOutro': autoSkipOutro,
        'rememberSkipMarks': rememberSkipMarks,
      };
}
