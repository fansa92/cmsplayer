import 'package:flutter_test/flutter_test.dart';

import 'package:cms_player/core/utils/play_error.dart';

void main() {
  test('常见内核报错翻成人话', () {
    expect(friendlyPlayError('HTTP error 404 Not Found'), contains('404'));
    expect(friendlyPlayError('HTTP error 403 Forbidden'), contains('403'));
    expect(friendlyPlayError('Connection timed out'), contains('超时'));
    expect(friendlyPlayError('tcp: ffurl_read returned 0xffffff99'),
        contains('网络'));
    expect(friendlyPlayError('Invalid data found when processing input'),
        contains('解析接口'));
    expect(friendlyPlayError('Error while decoding frame!'),
        contains('硬件解码'));
  });

  test('认不出的和空串返回 null', () {
    expect(friendlyPlayError(''), isNull);
    expect(friendlyPlayError('奇怪的错误'), isNull);
  });
}
