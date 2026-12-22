/// 把播放内核（mpv / ffmpeg）的原始报错翻成一句用户看得懂的话。
///
/// 原始报错像 `tcp: ffurl_read returned 0xffffff99`，对用户毫无意义；
/// 这里只认几类最常见的，认不出来返回 null，界面上就只显示原文。
String? friendlyPlayError(String raw) {
  final String s = raw.toLowerCase();
  if (s.isEmpty) return null;
  if (s.contains('404') || s.contains('not found')) {
    return '地址已失效（404），换条线路或换源试试';
  }
  if (s.contains('403') || s.contains('forbidden')) {
    return '资源站拒绝访问（403），可能要在源的高级选项里填 Referer 或 UA';
  }
  if (s.contains('ssl') ||
      s.contains('tls') ||
      s.contains('certificate') ||
      s.contains('handshake')) {
    return '安全连接失败，资源站的证书可能有问题';
  }
  if (s.contains('timed out') || s.contains('timeout') || s.contains('超时')) {
    return '连接超时：网络不稳，或资源站响应太慢';
  }
  if (s.contains('invalid data') ||
      s.contains('unrecognized file format') ||
      s.contains('failed to recognize')) {
    return '这个地址不是视频直链，可能要在源里填解析接口';
  }
  if (s.contains('decod') || s.contains('hwdec')) {
    return '解码失败：可以到设置里关掉「硬件解码」再试';
  }
  if (s.startsWith('tcp:') ||
      s.contains('connection') ||
      s.contains('network') ||
      s.contains('5xx') ||
      RegExp(r'\b50[0-4]\b').hasMatch(s)) {
    return '网络连接中断，或资源站暂时不可用';
  }
  return null;
}
