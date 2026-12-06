import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/constants.dart';
import '../../core/logger.dart';
import 'sync_payload.dart';
import 'sync_transport.dart';

/// 局域网发现协议的魔数。带上版本号，将来改了报文格式也不会和旧版互相误认。
const String _kMagic = 'CMSPLAYER_SYNC_V2';

/// 发现应答格式：`魔数|IP|端口|设备名|配对码`。
///
/// 配对码跟着发现应答一起下发，是"同网段即可信"这一假设下的便利设计：
/// 能收到这个广播的设备和主机在同一个二层网络里，本来就是"已经
/// 连上你家 Wi-Fi 的人"。它的作用是挡住公网扫描器和误连的陌生
/// CMSPlayer 实例，不是抵御同网段的攻击者 —— 后者拿不到也防不住。
/// 主机界面会同时提供"手动输入配对码"的入口，不依赖自动发现。
class LanPeer {
  const LanPeer({
    required this.ip,
    required this.port,
    this.name = '',
    this.pairCode = '',
  });

  final String ip;
  final int port;
  final String name;

  /// 主机下发的配对码。空表示主机没开认证。
  final String pairCode;

  String get label => name.isEmpty ? '$ip:$port' : '$name（$ip:$port）';

  /// 同网段的自动配对：客户端拿到就用，不必用户手输。
  bool get needsManualPair => pairCode.isEmpty;

  @override
  bool operator ==(Object other) =>
      other is LanPeer && other.ip == ip && other.port == port;

  @override
  int get hashCode => Object.hash(ip, port);
}

/// 取本机的局域网 IPv4。
///
/// 多网卡时取第一个非回环地址，通常就是 Wi-Fi / 有线网卡。
/// 拿不到就退回 127.0.0.1，界面里用户仍可手动填写。
Future<String> localLanAddress() async {
  try {
    final List<NetworkInterface> interfaces = await NetworkInterface.list(
      includeLoopback: false,
      includeLinkLocal: false,
      type: InternetAddressType.IPv4,
    );
    for (final NetworkInterface i in interfaces) {
      for (final InternetAddress a in i.addresses) {
        if (!a.isLoopback) return a.address;
      }
    }
  } on Object catch (e) {
    AppLog.w('Lan', 'list interfaces failed: $e');
  }
  return '127.0.0.1';
}

/// 局域网同步的**主机端**：本机起一个 HTTP 服务，别的设备来拉 / 来推。
///
/// 主机不做任何决策，拉取和合并都交给 [SyncService]，
/// 因此主机和客户端的合并规则完全一致。
class LanHost {
  LanHost({
    required this.provider,
    required this.applier,
    this.port = K.defaultLanPort,
    this.deviceName = '',
    this.pairCode = '',
    this.enableDiscovery = true,
  });

  /// 是否开启 UDP 发现服务。测试里关掉，免得抢固定的广播端口。
  final bool enableDiscovery;

  /// 取当前本地数据包，用于客户端的 `GET /sync`。
  final Future<SyncPayload> Function() provider;

  /// 把收到的数据包合进本地，返回合并结果，用于 `POST /sync`。
  final Future<SyncPayload> Function(SyncPayload incoming) applier;

  final int port;

  /// 设备名，仅用于局域网发现时给对端一个可读的名字，可随时改。
  String deviceName;

  /// 配对码。为空表示不启用认证（兼容旧版客户端，也方便测试）。
  ///
  /// 主机端在启动时生成一个 6 位数字码，显示在界面上；客户端连接时
  /// 必须带上同一个码，否则 401。用途是挡掉同网段里
  /// 没装 CMSPlayer 的人（扫描器、跑着旧版的对端）直接来拉数据 ——
  /// 播放记录和收藏不算敏感，但没理由白送。
  ///
  /// 构造时确定，运行期不变：用户想换码就重启一次主机。
  final String pairCode;

  HttpServer? _server;
  RawDatagramSocket? _discovery;
  StreamSubscription<RawSocketEvent>? _discoverySub;
  String _ip = '';

  bool get running => _server != null;

  /// 实际监听的端口。[port] 传 0 时由系统分配，测试里可以据此拿到真实端口。
  int get boundPort => _server?.port ?? port;

  /// 本机地址，形如 `192.168.1.5:8765`，显示给用户去别的设备上填。
  String get address => '$_ip:$boundPort';

  Future<void> start() async {
    if (_server != null) return;
    _ip = await localLanAddress();

    final HttpServer server =
        await HttpServer.bind(InternetAddress.anyIPv4, port);
    _server = server;
    server.listen(
      (HttpRequest req) => _handle(req),
      onError: (Object e) => AppLog.e('Lan', 'server error: $e'),
      cancelOnError: false,
    );

    // 发现服务尽力而为：某些平台 / 网络会拒绝绑定广播端口，
    // 那就让用户手动填 IP，不影响同步本身。
    if (enableDiscovery) await _startDiscovery();
  }

  Future<void> _startDiscovery() async {
    try {
      final RawDatagramSocket sock = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        K.lanDiscoveryPort,
        reuseAddress: true,
      );
      sock.broadcastEnabled = true;
      _discovery = sock;
      _discoverySub = sock.listen((RawSocketEvent event) {
        if (event != RawSocketEvent.read) return;
        final Datagram? d = sock.receive();
        if (d == null) return;
        final String text = utf8.decode(d.data, allowMalformed: true).trim();
        if (text != _kMagic) return;
        // V2 应答：末段是配对码，空串表示没开认证。
        // 老客户端只解析前四段，多出来的这一段会被忽略。
        final String reply =
            '$_kMagic|$_ip|$boundPort|$deviceName|$pairCode';
        try {
          sock.send(utf8.encode(reply), d.address, d.port);
        } on Object catch (e) {
          AppLog.w('Lan', 'discovery reply failed: $e');
        }
      });
    } on Object catch (e) {
      AppLog.w('Lan', 'discovery disabled: $e');
    }
  }

  /// 请求头里带配对码的名字。
  static const String _pairHeader = 'X-CmsPlayer-Pair';

  /// 生成一个 6 位配对码。
  ///
  /// 用 [DateTime] 的毫秒做种子而不是 Random.secure()：配对码只在
  /// 同网段内用一次，防的是自动化扫描，不是定向攻击；真要被盯上，
  /// 6 位数字码本来也拦不住。可预测的种子换来的是零依赖、五端一致。
  static String generatePairCode() {
    final int seed = DateTime.now().millisecondsSinceEpoch;
    final int code = seed % 1000000;
    return code.toString().padLeft(6, '0');
  }

  bool _authorized(HttpRequest req) {
    if (pairCode.isEmpty) return true; // 没开认证
    final String got = req.headers.value(_pairHeader) ?? '';
    return got == pairCode;
  }

  Future<void> _reject(HttpRequest req, int status, String why) async {
    req.response.statusCode = status;
    req.response.write(why);
    await req.response.close();
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      if (req.method == 'GET' && req.uri.path == '/') {
        // 浏览器里打开能直接看到这行字，方便确认地址和端口填对了没有。
        // 这一条不校验配对码：用户排查"地址填对了吗"时本来就要能打开。
        await _reply(
          req,
          200,
          ContentType.text,
          'CMSPlayer 同步服务\n本机地址：$address\n',
        );
        return;
      }
      if (req.uri.path != '/sync') {
        await _reject(req, HttpStatus.notFound, 'Not Found');
        return;
      }
      if (!_authorized(req)) {
        // 401 而不是 403：语义上就是"没带 credential"，客户端看到 401
        // 应该提示用户去主机上确认配对码，而不是当成网络错误重试。
        await _reject(req, HttpStatus.unauthorized, '配对码不对');
        return;
      }
      if (req.method == 'GET') {
        final SyncPayload payload = await provider();
        await _reply(req, 200, ContentType.json, payload.encode());
        return;
      }
      if (req.method == 'POST') {
        final String body = await utf8.decoder.bind(req).join();
        final SyncPayload? incoming = SyncPayload.decode(body);
        if (incoming == null) {
          await _reject(req, HttpStatus.badRequest, '无法解析同步数据');
          return;
        }
        final SyncPayload merged = await applier(incoming);
        await _reply(req, 200, ContentType.json, merged.encode());
        return;
      }
      await _reject(req, HttpStatus.methodNotAllowed, 'Method Not Allowed');
    } on Object catch (e, s) {
      AppLog.e('Lan', 'handle ${req.method} ${req.uri.path} failed: $e', s);
      try {
        req.response.statusCode = HttpStatus.internalServerError;
        req.response.write('$e');
        await req.response.close();
      } on Object {
        // 响应可能已经关掉了（例如客户端提前断开），再关一次会抛。
      }
    }
  }

  /// 统一的"写正文 + 关响应"出口。
  ///
  /// 每条成功路径都必须经过这里：HttpServer 的响应不 close 就不会
  /// flush，客户端会一直等到超时 —— 曾经把 '/' 的提示走单独分支，
  /// 忘了 close，结果浏览器打开主机地址直接挂死。
  Future<void> _reply(
    HttpRequest req,
    int status,
    ContentType contentType,
    String body,
  ) async {
    req.response.statusCode = status;
    req.response.headers.contentType = contentType;
    req.response.write(body);
    await req.response.close();
  }

  Future<void> stop() async {
    await _discoverySub?.cancel();
    _discoverySub = null;
    _discovery?.close();
    _discovery = null;
    final HttpServer? server = _server;
    _server = null;
    if (server != null) await server.close(force: true);
  }
}

/// 局域网同步的**客户端**：向主机拉取、推送。
class LanClient implements SyncTransport {
  LanClient({
    required this.host,
    this.port = K.defaultLanPort,
    this.pairCode = '',
    http.Client? client,
  }) : _client = client ?? http.Client();

  final String host;
  final int port;

  /// 配对码。空表示主机没开认证（或用户没填），请求时就不带这个头。
  final String pairCode;
  final http.Client _client;

  @override
  String get label => '局域网 $host';

  Uri get _uri => Uri.parse('http://$host:$port/sync');

  Map<String, String> get _headers => <String, String>{
        'User-Agent': K.defaultUserAgent,
        if (pairCode.isNotEmpty) 'X-CmsPlayer-Pair': pairCode,
      };

  /// HTTP 401 在局域网同步里只有一种含义：配对码不对。
  /// 转成中文提示，用户才知道该去主机上核对那 6 位数字。
  String _statusText(http.Response r) =>
      r.statusCode == 401 ? '配对码不对（HTTP 401）' : '对端返回 HTTP ${r.statusCode}';

  @override
  Future<SyncPayload?> download() async {
    final http.Response r = await _get();
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200) {
      throw SyncException(_statusText(r));
    }
    final SyncPayload? payload = SyncPayload.decode(r.body);
    if (payload == null) throw const SyncException('对端返回的数据无法解析');
    return payload;
  }

  @override
  Future<SyncPayload?> upload(SyncPayload payload) async {
    final http.Response r;
    try {
      r = await _client
          .post(
            _uri,
            headers: <String, String>{
              ..._headers,
              'Content-Type': 'application/json; charset=utf-8',
            },
            body: payload.encode(),
          )
          .timeout(K.syncTimeout);
    } on Object catch (e) {
      throw SyncException('连不上对方：$e', cause: e);
    }
    if (r.statusCode != 200) {
      throw SyncException(_statusText(r));
    }
    // 主机会把合并后的结果回传，我们再合一次才拿得到对方在我拉取之后的改动。
    return SyncPayload.decode(r.body);
  }

  Future<http.Response> _get() async {
    try {
      return await _client
          .get(_uri, headers: _headers)
          .timeout(K.syncTimeout);
    } on Object catch (e) {
      throw SyncException('连不上对方：$e', cause: e);
    }
  }

  @override
  void close() => _client.close();

  /// 在局域网内广播寻找主机，返回找到的对端列表。
  ///
  /// 这是一次性的尽力探测：超时就返回已找到的那些，不抛异常 ——
  /// 找不到主机是完全正常的使用场景（手机热点下就没有），
  /// 拿错误去吓唬用户没有意义。
  static Future<List<LanPeer>> discover({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final List<LanPeer> found = <LanPeer>[];
    RawDatagramSocket? sock;
    StreamSubscription<RawSocketEvent>? sub;
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0,
          reuseAddress: true);
      sock.broadcastEnabled = true;
      sub = sock.listen((RawSocketEvent event) {
        if (event != RawSocketEvent.read) return;
        final Datagram? d = sock?.receive();
        if (d == null) return;
        final List<String> parts =
            utf8.decode(d.data, allowMalformed: true).trim().split('|');
        // 前三段是必需的；后两段（设备名、配对码）兼容缺失。
        // 这样 V1 主机（无配对码段）仍能被发现，只是客户端拿不到码。
        if (parts.length < 3 || parts[0] != _kMagic) return;
        final LanPeer peer = LanPeer(
          ip: parts[1],
          port: int.tryParse(parts[2]) ?? K.defaultLanPort,
          name: parts.length > 3 ? parts[3] : '',
          pairCode: parts.length > 4 ? parts[4] : '',
        );
        if (!found.contains(peer)) {
          found.add(peer);
          AppLog.d('Lan', 'found peer ${peer.label}');
        }
      });

      sock.send(
        utf8.encode(_kMagic),
        InternetAddress('255.255.255.255'),
        K.lanDiscoveryPort,
      );
      await Future<void>.delayed(timeout);
    } on Object catch (e) {
      AppLog.w('Lan', 'discover failed: $e');
    } finally {
      await sub?.cancel();
      sock?.close();
    }
    return found;
  }
}
