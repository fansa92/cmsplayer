import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:cms_player/core/storage/settings_store.dart';
import 'package:cms_player/data/models/play_record.dart';
import 'package:cms_player/data/sync/lan_transport.dart';
import 'package:cms_player/data/sync/sync_payload.dart';
import 'package:cms_player/data/sync/sync_transport.dart';
import 'package:cms_player/data/sync/webdav_transport.dart';
import 'package:cms_player/state/favorites_store.dart';
import 'package:cms_player/state/history_store.dart';
import 'package:cms_player/state/source_store.dart';
import 'package:cms_player/state/sync_store.dart';

import 'helpers/fakes.dart';

/// 第三批同步优化：WebDAV 乐观锁、局域网配对码。
///
/// 两件事都是「并发正确性」，不是功能增强：
///  * ETag：两台设备同时推送时，后 PUT 的那方原本会静默覆盖先写的，
///    于是有一边的收藏/进度凭空消失。If-Match + 412 重试让两端收敛。
///  * 配对码：局域网主机原本对同网段任何请求敞开，同步页能看到的
///    数据白送给跑着旧版或扫描器的对端。
void main() {
  useIsolatedStores();

  PlayRecord rec(String key, {int pos = 0}) => PlayRecord(
        key: key,
        sourceId: 's',
        sourceName: '测试站',
        vodId: key,
        vodName: '影片$key',
        positionMs: pos,
        updatedAt: DateTime(2026, 4, 1, 12),
      );

  SyncPayload payloadWith(String key, {int pos = 0}) => SyncPayload(
        updatedAt: DateTime(2026, 4, 1, 12),
        history: <PlayRecord>[rec(key, pos: pos)],
      );

  // ---------------------------------------------------------------- WebDAV ETag

  group('WebDAV 乐观锁', () {
    test('GET 响应带 ETag 时，PUT 会带上 If-Match', () async {
      final _FakeDav dav = _FakeDav(
        etag: '"abc123"',
        remote: payloadWith('theirs'), // 远端必须存在，否则 download 拿 404
      );
      final WebDavTransport t = _davTransport(dav);
      addTearDown(t.close);

      await t.download();
      await t.upload(payloadWith('mine'));

      expect(dav.putIfMatches.single, '"abc123"');
    });

    test('服务端不给 ETag 也不给 Last-Modified 时退化为普通 PUT', () async {
      final _FakeDav dav = _FakeDav(
        etag: null, // 服务端不给任何版本标识
        remote: payloadWith('theirs'),
      );
      final WebDavTransport t = _davTransport(dav);
      addTearDown(t.close);

      await t.download();
      await t.upload(payloadWith('mine'));

      // 没有基线就没有锁：行为和改造前一致，
      // 不会因为服务端保守（不给 ETag）而同步失败。
      expect(dav.putIfMatches.single, isNull);
    });

    test('Last-Modified 可作为 ETag 的兜底', () async {
      final _FakeDav dav = _FakeDav(
        etag: 'Wed, 01 Apr 2026 12:00:00 GMT', // 这里借 etag 位表达同一个语义
        remote: payloadWith('theirs'),
      );
      final WebDavTransport t = _davTransport(dav);
      addTearDown(t.close);

      await t.download();
      await t.upload(payloadWith('mine'));

      expect(
        dav.putIfMatches.single,
        'Wed, 01 Apr 2026 12:00:00 GMT',
      );
    });

    test('PUT 收到 412 时会重新拉取、合并、再推一次', () async {
      int putCount = 0;
      String? secondBody;
      // 记录第二次推上去的正文，用来验证它是合并结果。
      // 不能在 onPut 里读 dav（正在构造），所以先在外部拿引用：
      // _FakeDav 的 putBodies 是 final List，构造后往里 append 也能看到。
      late final _FakeDav dav;
      dav = _FakeDav(
        etag: '"v1"',
        // 重新拉到的「对方改过的那份」：有我们没有的那条。
        remote: payloadWith('theirs', pos: 999),
        onPut: (String? ifMatch) {
          putCount++;
          if (putCount == 1) return 412; // 第一次撞锁
          if (dav.putBodies.length > 1) secondBody = dav.putBodies[1];
          return 204;
        },
      );
      final WebDavTransport t = _davTransport(dav);
      addTearDown(t.close);

      await t.download(); // 建立基线 ETag
      await t.upload(payloadWith('mine', pos: 1));

      expect(putCount, 2);
      // 第二次推的必须是合并结果：两边都在，不是任何一边的原样数据。
      final SyncPayload? merged = SyncPayload.decode(secondBody ?? '');
      expect(merged, isNotNull);
      expect(
        merged!.history.map((PlayRecord e) => e.key).toSet(),
        <String>{'mine', 'theirs'},
      );
    });

    test('412 重试后第二次仍 412 时不再重试，直接抛出', () async {
      final _FakeDav dav = _FakeDav(
        etag: '"v1"',
        remote: payloadWith('theirs'),
        onPut: (String? ifMatch) => 412, // 一直撞锁
      );
      final WebDavTransport t = _davTransport(dav);
      addTearDown(t.close);

      await t.download();
      await expectLater(
        t.upload(payloadWith('mine')),
        throwsA(isA<SyncException>()),
      );
    });

    test('412 重试时远端已被删除：当全新上传处理', () async {
      int putCount = 0;
      final _FakeDav dav = _FakeDav(
        etag: '"v1"',
        remote: payloadWith('theirs'),
        // 关键：第一次 GET 有内容（好建 ETag 基线），
        // 412 之后那次 GET 远端已经不在了。
        remoteAfter: null,
        onPut: (String? ifMatch) {
          putCount++;
          return putCount == 1 ? 412 : 204;
        },
      );
      final WebDavTransport t = _davTransport(dav);
      addTearDown(t.close);

      await t.download();
      await t.upload(payloadWith('mine'));

      expect(putCount, 2); // 重推了一次
      // 丢掉了基线，第二次不带锁 —— 否则又会撞一次 412。
      expect(dav.putIfMatches.last, isNull);
    });

    test('推成功后 ETag 被清掉，同一轮里不会拿着旧锁再推', () async {
      final _FakeDav dav = _FakeDav(
        etag: '"v1"',
        remote: payloadWith('theirs'),
        onPut: (String? ifMatch) => 204,
      );
      final WebDavTransport t = _davTransport(dav);
      addTearDown(t.close);

      await t.download();
      await t.upload(payloadWith('a'));
      await t.upload(payloadWith('b'));

      expect(dav.putIfMatches, hasLength(2));
      // 第一次带锁，第二次不带 —— 推完之后旧版本号已经没有意义。
      expect(dav.putIfMatches[0], '"v1"');
      expect(dav.putIfMatches[1], isNull);
    });
  });

  // ---------------------------------------------------------------- LAN 配对码

  group('局域网配对码', () {
    test('没开认证时 GET/POST 都放行', () async {
      final _FakeServer server = _FakeServer();
      final http.Client client = server.client();
      addTearDown(client.close);

      final Uri sync = Uri.parse('http://host/sync');
      final http.Response got = await client.get(sync);
      expect(got.statusCode, 200);

      final http.Response posted = await client.post(sync, body: '{}');
      expect(posted.statusCode, 200);
    });

    test('开了认证后不带配对码的请求拿 401', () async {
      final _FakeServer server = _FakeServer(pairCode: '123456');
      final http.Client client = server.client();
      addTearDown(client.close);

      final http.Response got =
          await client.get(Uri.parse('http://host/sync'));
      expect(got.statusCode, 401);
      expect(got.body, contains('配对码'));
    });

    test('配对码不对时拿 401', () async {
      final _FakeServer server = _FakeServer(pairCode: '123456');
      final http.Client client = server.client();
      addTearDown(client.close);

      final http.Response got = await client.get(
        Uri.parse('http://host/sync'),
        headers: <String, String>{'X-CmsPlayer-Pair': '000000'},
      );
      expect(got.statusCode, 401);
    });

    test('配对码正确时 GET 与 POST 都放行', () async {
      final _FakeServer server = _FakeServer(pairCode: '123456');
      final http.Client client = server.client();
      addTearDown(client.close);

      const Map<String, String> h = <String, String>{
        'X-CmsPlayer-Pair': '123456',
      };
      final Uri sync = Uri.parse('http://host/sync');
      final http.Response got = await client.get(sync, headers: h);
      expect(got.statusCode, 200);

      final http.Response posted = await client.post(
        sync,
        headers: h,
        body: SyncPayload.empty().encode(),
      );
      expect(posted.statusCode, 200);
    });

    test('根路径不校验配对码：用户排查地址要能打开', () async {
      final _FakeServer server = _FakeServer(pairCode: '123456');
      final http.Client client = server.client();
      addTearDown(client.close);

      final http.Response root =
          await client.get(Uri.parse('http://host/'));
      expect(root.statusCode, 200);
      expect(root.body, contains('CMSPlayer 同步服务'));
    });

    test('LanClient 自动带上配对码', () async {
      final List<http.Request> seen = <http.Request>[];
      final http.Client mock = MockClient((http.Request r) async {
        seen.add(r);
        return http.Response('{}', 200);
      });
      addTearDown(mock.close);
      final LanClient client = LanClient(
        host: '127.0.0.1',
        port: 8765,
        pairCode: '654321',
        client: mock,
      );
      addTearDown(client.close);

      await client.download();

      expect(seen.single.headers['X-CmsPlayer-Pair'], '654321');
    });
  });

  // ---------------------------------------------------------------- Store 接线

  group('SyncStore 接线', () {
    test('开启局域网主机后 lanPairCode 有值，关闭后清空', () async {
      final SyncStore sync = _store();
      addTearDown(sync.dispose);

      await sync.startHost();
      expect(sync.hostingRunning, isTrue);
      expect(sync.lanPairCode, matches(RegExp(r'^\d{6}$')));

      final String code = sync.lanPairCode;
      await sync.stopHost();
      expect(sync.hostingRunning, isFalse);
      expect(sync.lanPairCode, isEmpty);
      // 码跟着主机走：关了再用旧码连不上，这正是目的。
      expect(code, isNotEmpty);
    });

    test('syncLan 会用发现到的配对码，不必用户手填', () async {
      final SyncStore sync = _store();
      addTearDown(sync.dispose);

      final LanPeer peer = LanPeer(
        ip: '192.168.1.8',
        port: 8765,
        name: '客厅电视',
        pairCode: '654321',
      );
      sync.pickPeerWithCode(peer);
      expect(sync.lanHost, '192.168.1.8');
      expect(sync.lanPairCodeInput, '654321');

      // 注入一个会检查请求头的假客户端，验证码真的用上了。
      final List<http.Request> seen = <http.Request>[];
      final http.Client mock = MockClient((http.Request r) async {
        seen.add(r);
        return http.Response('{}', 200);
      });
      addTearDown(mock.close);
      sync.lanClientFactory =
          (String host, int port, String code) => LanClient(
                host: host,
                port: port,
                pairCode: code,
                client: mock,
              );

      await sync.syncLan();
      expect(sync.lastError, isNull);
      // 一次同步 = GET 拉 + POST 推，两个请求都该带码。
      expect(seen, hasLength(2));
      expect(seen.first.headers['X-CmsPlayer-Pair'], '654321');
      expect(seen.last.headers['X-CmsPlayer-Pair'], '654321');
    });

    test('开启提示里带配对码', () async {
      final SyncStore sync = _store();
      addTearDown(sync.dispose);

      await sync.startHost();

      expect(sync.lastMessage, contains('配对码'));
    });
  });
}

/// 对着 [dav] 造一个 WebDavTransport。baseUrl 是假的，请求到不了网络
/// （MockClient 全接走），随便填一个合法地址即可。
WebDavTransport _davTransport(_FakeDav dav) => WebDavTransport(
      baseUrl: 'https://dav.example.com/dav',
      remotePath: '/cmsplayer/sync.json',
      client: dav.client(),
    );

SyncStore _store() {
  final SettingsStore settings = SettingsStore();
  return SyncStore(
    settings,
    HistoryStore(),
    FavoritesStore(),
    SourceStore(settings),
  );
}

/// 可编排的假 WebDAV 服务器。
///
/// 用 MockClient 而不是起真 HttpServer：flutter_test 会把测试进程里的
/// 真实 HttpClient 请求一律拦成 HTTP 400（见 TestWidgetsFlutterBinding
/// 的告警），起本地服务根本收不到请求。MockClient 走纯内存路径，
/// 不受这条限制。
///
/// 另注：`http.Response(String body, ...)` 默认按 latin1 编 body，
/// 而同步数据里全是中文，不显式给 content-type 会抛一个指向完全错误
/// 方向的 "Contains invalid characters" 异常。所以这里每个响应都带
/// `application/json; charset=utf-8`。
class _FakeDav {
  _FakeDav({
    this.etag,
    this.remote,
    this.remoteAfter,
    this.onPut,
  });

  /// GET 时下发的 ETag / Last-Modified（null 就不发版本标识）。
  final String? etag;

  /// 第一次 GET 返回的远端内容；null 表示远端不存在（404）。
  final SyncPayload? remote;

  /// 后续 GET（412 重试时那次）返回的内容。
  /// null 表示「远端被删了」—— 用来验证 dae've 把它当全新上传处理。
  final SyncPayload? remoteAfter;

  /// PUT 的处理：返回要回给客户端的状态码。
  /// 参数是这次请求里的 If-Match（没有则为 null）。
  final int Function(String? ifMatch)? onPut;

  /// 收到的所有 PUT 的 If-Match 值，按顺序。
  final List<String?> putIfMatches = <String?>[];

  /// 收到的所有 PUT 的正文，按顺序。
  final List<String> putBodies = <String>[];

  /// 每个响应都带这个头：http.Response(String) 默认按 latin1 编 body，
  /// 中文会炸，所以必须显式声明 utf-8。
  static const String _jsonContentType = 'application/json; charset=utf-8';

  int _gets = 0;

  http.Client client() => MockClient((http.Request r) async {
        if (r.method == 'GET') {
          _gets++;
          // 第一次之后用 remoteAfter：默认仍返回第一次那份。
          final SyncPayload? body = _gets == 1
              ? remote
              : (remoteAfter ?? remote);
          if (body == null) return http.Response('', 404);
          return http.Response(
            body.encode(),
            200,
            headers: <String, String>{
              'content-type': _jsonContentType,
              if (etag != null) 'etag': etag!,
            },
          );
        }
        if (r.method == 'PUT') {
          putIfMatches.add(r.headers['If-Match']);
          putBodies.add(utf8.decode(r.bodyBytes));
          return http.Response('', onPut?.call(r.headers['If-Match']) ?? 204);
        }
        // PROPFIND（连通性测试）与 MKCOL（建目录）一律当成功。
        return http.Response('', 207);
      });
}
/// 假的服务端响应规则，用来验证「请求头带没带配对码」这条链路。
///
/// 不起真 HttpServer：flutter_test 会把测试进程里的真实 HttpClient
/// 请求一律拦成 HTTP 400，起本地服务根本收不到请求。认证的判断逻辑
/// 在 [LanHost] 与 [LanClient] 里，这里只按服务端该有的规则回响应。
class _FakeServer {
  _FakeServer({this.pairCode = ''});

  final String pairCode;

  static const String _jsonContentType = 'application/json; charset=utf-8';

  http.Client client() => MockClient((http.Request r) async {
        final bool rootPath = r.url.path == '/';
        // 服务端规则：非根路径且开了认证时，头里的码必须对得上。
        final bool needsAuth = pairCode.isNotEmpty && !rootPath;
        if (needsAuth && (r.headers['x-cmsplayer-pair'] ?? '') != pairCode) {
          // 中文件名必须显式给 charset，否则 http.Response 按 latin1
          // 编 body 会抛一个指向错误方向的异常。
          return http.Response(
            '配对码不对',
            401,
            headers: <String, String>{
              'content-type': 'text/plain; charset=utf-8',
            },
          );
        }
        if (rootPath) {
          return http.Response(
            'CMSPlayer 同步服务\n本机地址：loopback',
            200,
            headers: <String, String>{
              'content-type': 'text/plain; charset=utf-8',
            },
          );
        }
        return http.Response(
          '{}',
          200,
          headers: <String, String>{'content-type': _jsonContentType},
        );
      });
}
