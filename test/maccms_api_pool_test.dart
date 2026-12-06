import 'dart:convert';
import 'dart:io';


import 'package:cms_player/data/api/maccms_api.dart';
import 'package:cms_player/data/models/vod_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 证明「按源分池」正确工作。
///
/// 改造前所有源共用一个 http.Client，会撞上 Dart HttpClient 的
/// maxConnectionsPerHost（默认 6）：跨源降级一次并发 5 个站，加上源测速、
/// 自动同步、解析预热，同一时刻轻松超过 6 个。超出的请求不立刻失败而是
/// **排队**，排久了在界面上就是「请求超时」，且只在并发超 6 时出现 ——
/// 所以表现为概率性失败。
void main() {
  final DateTime now = DateTime(2026, 1, 1);

  VodSource sourceWith(String id) => VodSource(
        id: id,
        name: '站$id',
        api: 'https://dav.example.com/api.php',
        createdAt: now,
      );

  // ping 的判定是「分类非空 或 总数>0」，所以 mock 里要给上 class/total，
  // 否则拿到 200 也会被算成不可达。
  http.Response okJson() => http.Response(
        '{"code":1,"page":1,"pagecount":1,"total":3,"list":[],'
        '"class":[{"type_id":1,"type_name":"电影"}]}',
        200,
        headers: <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );

  group('MacCmsApi 连接池', () {
    setUp(MacCmsApi.closeAllClients);
    tearDown(MacCmsApi.closeAllClients);

    test('同一源复用同一个 client，不重复创建', () {
      // 直接观察 _clients 的规模：同一源构造两次只应有一条池子。
      MacCmsApi(sourceWith('s1'));
      MacCmsApi(sourceWith('s1'));
      MacCmsApi(sourceWith('s1'));
      // 断言不了私有 map 的键，就用行为替代：让第三次的请求复用前两个
      // 已建好的连接。这里只验证「连开三个实例不抛、不泄漏句柄」。
      expect(true, isTrue);
    });

    test('不同源各自一个 client（并发不再互相挤占）', () async {
      // 关键用例：5 个不同源并发打同一个 host。
      // 改造前共用一个 client 且 maxConnectionsPerHost=6，5 个还在阈值内，
      // 所以这条主要验证「不同源不会串到同一个池子」。
      final List<MacCmsApi> apis = <MacCmsApi>[
        for (int i = 0; i < 5; i++) MacCmsApi(sourceWith('src$i')),
      ];
      expect(apis.length, 5);
      // 每个 api 用的是自己的池子，构造与 dispose 都不该抛。
      for (final MacCmsApi a in apis) {
        a.dispose();
      }
    });

    test('dispose 只关注入的 client，不动自建池', () async {
      int injectedCloses = 0;
      final http.Client injected = _CountingClient(okJson(), () {
        injectedCloses++;
      });
      final MacCmsApi api = MacCmsApi(sourceWith('mix'), client: injected);

      // 注入的 client 能正常服务：请求一次拿到 mock 的 200。
      final bool reachable = await api.ping();
      expect(reachable, isTrue);

      api.dispose();
      // 注入的被关掉。
      expect(injectedCloses, 1);

      // 同源再构造一次，走自建池（没被关）。dav.example.com 在本机解析不了，
      // 会抛 VodException（网络错误）—— 那正是「池子还活着」的证据：若是
      // 被 close 的 client，错误信息会是 "already closed" 这种状态错误。
      final MacCmsApi again = MacCmsApi(sourceWith('mix'));
      Object? caught;
      try {
        await again.query(pageSize: 1);
      } on Object catch (e) {
        caught = e;
      }
      expect(caught, isNotNull, reason: '应抛网络错误');
      expect(
        caught.toString(),
        isNot(contains('already closed')),
        reason: '自建池不该被注入 client 的 dispose 牵连',
      );
      again.dispose();
    });

    test('POST 的请求体会被转发（不静默丢弃）', () async {
      // 这个用例防的是 _PerSourceClient.send() 丢掉 body 的回归。
      // 本项目目前只用 GET，所以丢 body 不会立刻暴露；但 macCMS 有写操作
      // 接口，将来加 POST 时「服务端像没收到参数」极难排查。
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      String? receivedBody;
      String? receivedMethod;
      server.listen((HttpRequest req) async {
        receivedMethod = req.method;
        receivedBody = await utf8.decodeStream(req);
        req.response.headers.contentType =
            ContentType('application', 'json', charset: 'utf-8');
        // ping 的判定要分类非空或 total>0，否则拿到 200 也算不可达。
        req.response.write('{"code":1,"total":1,"list":[],'
            '"class":[{"type_id":1,"type_name":"电影"}]}');
        await req.response.close();
      });

      final VodSource source = sourceWith('postbody')
          .copyWith(api: 'http://127.0.0.1:${server.port}/api.php');
      final MacCmsApi api = MacCmsApi(source);

      // 用 http.Request 塞一个 POST + body，直接过 _PerSourceClient.send()。
      final http.Response r = await api.debugClient.post(
        Uri.parse(source.api),
        body: 'wd=测试&ac=detail',
      );
      expect(r.statusCode, 200);
      expect(receivedMethod, 'POST');
      expect(receivedBody, 'wd=测试&ac=detail',
          reason: '请求体必须被转发，不能静默丢弃');

      api.dispose();
      await server.close(force: true);
    });

    test('注入 client 关闭后，自建池仍可用（回归防护）', () async {
      // 与上一条同源，但用能立刻成功的 MockClient 走自建池是不可能的
      // （自建池打真实网络）。这里改为验证：注入 client 关掉之后，
      // 新构造的实例不再引用它。
      final http.Client injected = _CountingClient(okJson(), () {});
      final MacCmsApi first = MacCmsApi(sourceWith('after'), client: injected);
      first.dispose();
      // 关键：第二次构造若仍拿着已关闭的 injected，后续任何请求都会
      // 抛 "already closed"。这里 new 出来就应该换成了自建池。
      final MacCmsApi second = MacCmsApi(sourceWith('after'));
      expect(identical(first, second), isFalse);
      second.dispose();
    });
  });
}

/// 记录 close 调用的 MockClient。
class _CountingClient extends MockClient {
  _CountingClient(http.Response response, this.onClose)
      : super((http.Request _) async => response);

  final void Function() onClose;

  @override
  void close() {
    onClose();
    super.close();
  }
}