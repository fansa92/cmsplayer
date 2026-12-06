import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/storage/app_dirs.dart';

/// 极简日志封装：console 输出在 release 构建下静默。
///
/// 另外有一个轻量的**网络失败日志** [net]，始终写文件（不进 console）：
/// release 构建里 kDebugMode 恒为 false，debugPrint 全部看不到，资源站
/// 「请求超时」这类问题只能看到界面上那句笼统提示，拿不到任何现场 ——
/// 哪个 url、耗时多久、是 TimeoutException 还是 SocketException。
/// 开一个开关 [enabled]：默认开，失败请求写进数据目录下的
/// network_debug.log，用户把文件发过来就能定位。
class AppLog {
  AppLog._();

  /// 网络失败日志开关。排查线上问题时保持 true。
  static const bool enabled = true;

  /// 输出目标。null 表示拿不到文件（只读环境），net() 直接跳过。
  static IOSink? _sink;

  static bool _initFailed = false;

  static IOSink? _getSink() {
    if (_sink != null || _initFailed) return _sink;
    try {
      final Directory base = AppDirs.isReady ? AppDirs.data : AppDirs.fallback;
      _sink = File('${base.path}${Platform.pathSeparator}network_debug.log')
          .openWrite(mode: FileMode.append);
      return _sink;
    } on Object {
      // 拿不到目录就静默跳过，绝不影响主流程。
      _initFailed = true;
      return null;
    }
  }

  static void d(String tag, Object message) {
    if (kDebugMode) debugPrint('[$tag] $message');
  }

  /// 同步这类"失败了但不影响主流程"的情况用这个级别。
  ///
  /// 夹在 d 和 e 之间：比 debug 显眼（release 前排查网络问题时要靠它），
  /// 又不至于像 e 那样看着像致命错误。
  static void w(String tag, Object message) {
    if (kDebugMode) debugPrint('[$tag][WARN] $message');
  }

  static void e(String tag, Object error, [StackTrace? stack]) {
    if (kDebugMode) {
      debugPrint('[$tag][ERROR] $error');
      if (stack != null) debugPrint('[$tag][STACK] $stack');
    }
  }

  /// 带耗时的网络**失败**日志（成功请求不打点，控制体积）。
  ///
  /// [kind] 传稳定字符串（`TimeoutException` / `SocketException` / 异常类名），
  /// 方便事后 grep；[message] 是错误详情。
  static void net(
    String tag,
    String url,
    Duration elapsed,
    String kind, [
    String? message,
  ]) {
    if (!enabled) return;
    final IOSink? out = _getSink();
    if (out == null) return;
    try {
      out.writeln(
          '${DateTime.now().toIso8601String()} [$tag] ${url} '
          '${elapsed.inMilliseconds}ms $kind'
          '${message == null ? '' : ' $message'}');
    } on Object {
      // 写失败不影响主流程。
    }
  }
}
