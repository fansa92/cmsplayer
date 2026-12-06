import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/constants.dart';
import '../../core/logger.dart';
import 'sync_merge.dart';
import 'sync_payload.dart';
import 'sync_transport.dart';

/// WebDAV 同步通道。
///
/// 只用到四个方法：`PROPFIND` 测连通、`MKCOL` 建目录、`GET` 拉、`PUT` 推。
/// 全部走现有的 `http` 包，不引入任何新依赖。
class WebDavTransport implements SyncTransport {
  WebDavTransport({
    required this.baseUrl,
    this.username = '',
    this.password = '',
    String remotePath = K.defaultWebDavPath,
    http.Client? client,
  })  : remotePath =
            remotePath.trim().isEmpty ? K.defaultWebDavPath : remotePath.trim(),
        _client = client ?? http.Client();

  final String baseUrl;
  final String username;
  final String password;
  final String remotePath;
  final http.Client _client;

  /// 上一次 [download] 拿到的 ETag（或 Last-Modified 兜底）。
  ///
  /// 推送时带上 `If-Match`：如果远端在我们拉取之后被别的设备改过，
  /// 服务器会回 412，我们就知道「合并基于的旧版本」已经不值钱了 ——
  /// 此刻盲目 PUT 会把对方刚写的记录盖掉。
  ///
  /// 不是所有 WebDAV 服务都发 ETag（坚果云发，某些自建 Nextcloud
  /// 配置下不发），所以拿 Last-Modified 兜底；两头都没有就退化成
  /// 无锁推送，行为和改造前完全一致。
  String? _etag;

  /// 412 之后的自动重试次数。只在同一次 [upload] 内重试，且最多一次 ——
  /// 重试的逻辑是「重新拉、重新合、再推」，第二次再 412 就认输，
  /// 把冲突交给用户手动处理，不无限循环。
  int _conflictRetries = 0;

  @override
  String get label => 'WebDAV';

  /// 远端文件地址。
  ///
  /// baseUrl 可能自己就带一段路径（`https://dav.example.com/dav/`），
  /// 这种情况下远端路径要接在后面，而不是把人家的路径顶掉。
  Uri get fileUri {
    final String base = baseUrl.trim();
    if (base.isEmpty) throw const SyncException('还没填写 WebDAV 地址');
    final Uri baseUri = Uri.tryParse(base.endsWith('/') ? base : '$base/') ??
        (throw SyncException('WebDAV 地址不是合法 URL：$base'));
    if (!baseUri.isScheme('http') && !baseUri.isScheme('https')) {
      throw SyncException('WebDAV 地址必须是 http(s)：$base');
    }
    // 去掉开头的斜杠，让它以「相对」身份接到 baseUrl 之后。
    String rel = remotePath.replaceFirst(RegExp(r'^/+'), '');
    if (rel.isEmpty) rel = K.defaultWebDavPath.replaceFirst(RegExp(r'^/+'), '');
    return baseUri.resolveUri(Uri(path: rel));
  }

  /// 请求头。
  Map<String, String> get _headers => <String, String>{
        'User-Agent': K.defaultUserAgent,
        'Content-Type': 'application/json; charset=utf-8',
        if (username.isNotEmpty)
          'Authorization':
              'Basic ${base64Encode(utf8.encode('$username:$password'))}',
      };

  // ---------------------------------------------------------------- 传输

  @override
  Future<SyncPayload?> download() async {
    // 404 在这里是「远端还没有同步文件」的正常状态，必须让 download
    // 自己判。走 _send 默认的统一检查会先抛「路径不存在」，
    // 结果就是首次同步永远失败。
    final http.Response r =
        await _send('GET', fileUri, throwOnHttpError: false);
    if (r.statusCode == 404) return null;
    _ensureOk(r);
    _etag = r.headers['etag'] ?? r.headers['last-modified'];
    final String text = utf8.decode(r.bodyBytes, allowMalformed: true);
    final SyncPayload? payload = SyncPayload.decode(text);
    if (payload == null) {
      throw const SyncException('远端同步文件无法解析，可能已损坏');
    }
    return payload;
  }

  @override
  Future<SyncPayload?> upload(SyncPayload payload) async {
    await _ensureDirs();

    // 没有基线版本号（首次上传 / 服务端不给）时退化为普通 PUT。
    final String? etag = _etag;
    if (etag == null || _conflictRetries > 0) {
      return _put(payload);
    }

    final http.Response r = await _send(
      'PUT',
      fileUri,
      body: payload.encode(),
      extraHeaders: <String, String>{'If-Match': etag},
      throwOnHttpError: false,
    );
    // 412 = 前提失败：远端在我们拉取后被改过。
    //
    // 不抛给用户「同步失败」—— 这是可自愈的：重新拉、重新合、再推
    // 一次。两台设备同时同步时赢的那方会拿到对方的改动，输的那方
    // 走这条路，最终两端还是收敛到同一份数据。
    if (r.statusCode == 412) {
      _conflictRetries++;
      AppLog.d('WebDav', 'If-Match 412，重新拉取合并后重试');
      final SyncPayload? remote = await download();
      if (remote != null) {
        final SyncPayload merged = SyncMerger.merge(remote, payload);
        _conflictRetries = 0; // 重试成功后归零
        return _put(merged);
      }
      // 远端被删了：当全新上传处理，丢掉锁重新推。
      _etag = null;
      _conflictRetries = 0;
      return _put(payload);
    }
    _ensureOk(r);
    // 推成功之后这个基线版本号就作废了：远端现在是我们刚发的那份，
    // 任何后续推送都必须重新 download 拿新 ETag，否则会拿旧锁去比
    // 当前内容，白白换来一个 412。不清的话表现为「第二次同步必然
    // 撞锁、要多绕一轮网络请求」。
    _etag = null;
    return null;
  }

  /// 无锁推送。[upload] 的重试路径与

  /// 连通性测试。成功时无返回值，失败抛 [SyncException]。
  Future<void> test() async {
    final Uri dir = fileUri.replace(
      pathSegments:
          fileUri.pathSegments.where((String s) => s.isNotEmpty).toList()
            ..removeLast(),
    );
    // 自己判状态码：走 _send 默认的统一检查会把 401/404 先转成通用文案，
    // test() 里针对连通性测试的提示就永远到不了界面。
    final http.Response r =
        await _send('PROPFIND', dir, depth: '0', throwOnHttpError: false);
    if (r.statusCode == 401 || r.statusCode == 403) {
      throw const SyncException('账号或密码不对（HTTP 401）');
    }
    if (r.statusCode == 404) {
      throw const SyncException('地址不存在（HTTP 404），请检查路径');
    }
    if (r.statusCode >= 200 && r.statusCode < 300) return;
    throw SyncException(
      '服务器返回 HTTP ${r.statusCode}，它可能不支持 WebDAV',
    );
  }

  @override
  void close() => _client.close();

  // ---------------------------------------------------------------- 内部

  /// 逐级建目录。已存在时多数服务器回 405，属正常情况。
  Future<void> _ensureDirs() async {
    final List<String> segs =
        fileUri.pathSegments.where((String s) => s.isNotEmpty).toList();
    if (segs.length <= 1) return;
    segs.removeLast(); // 最后一段是文件名

    String prefix = '${fileUri.scheme}://${fileUri.authority}';
    for (final String s in segs) {
      prefix = '$prefix/${Uri.encodeComponent(s)}';
      try {
        final http.Response r = await _send('MKCOL', Uri.parse('$prefix/'),
            throwOnHttpError: false);
        // 201 = 刚建好，405 = 早就存在，301/401 交给后续请求去报错。
        if (r.statusCode == 201 || r.statusCode == 405) continue;
        AppLog.w('WebDav', 'MKCOL $prefix -> ${r.statusCode}');
      } on Object catch (e) {
        // 建目录失败不一定是致命的：有些服务器不允许 MKCOL，
        // 但 PUT 时会自动创建。真正失败会在 PUT 那一步暴露出来。
        AppLog.w('WebDav', 'MKCOL $prefix failed: $e');
      }
    }
  }

  /// 无锁推送。[upload] 的重试路径与「服务端不给 ETag」都走这里。
  Future<SyncPayload?> _put(SyncPayload payload) async {
    final http.Response r = await _send(
      'PUT',
      fileUri,
      body: payload.encode(),
      throwOnHttpError: false,
    );
    _ensureOk(r);
    // 推完之后 ETag 就过期了，清掉：下一次 [upload] 不该拿着旧锁。
    // 同一轮同步里 [download] 已经跑过，所以这不会影响本次合并。
    _etag = null;
    return null;
  }

  Future<http.Response> _send(
    String method,
    Uri uri, {
    String? body,
    String? depth,
    Map<String, String> extraHeaders = const <String, String>{},
    bool throwOnHttpError = true,
  }) async {
    final http.Request request = http.Request(method, uri);
    request.headers.addAll(_headers);
    if (depth != null) request.headers['Depth'] = depth;
    request.headers.addAll(extraHeaders);
    if (body != null) request.bodyBytes = utf8.encode(body);

    final http.StreamedResponse streamed;
    try {
      streamed = await _client.send(request).timeout(K.syncTimeout);
    } on Object catch (e) {
      throw SyncException('连不上 WebDAV：$e', cause: e);
    }
    final http.Response response =
        await http.Response.fromStream(streamed).timeout(K.syncTimeout);
    if (throwOnHttpError) _ensureOk(response);
    return response;
  }

  void _ensureOk(http.Response r) {
    if (r.statusCode >= 200 && r.statusCode < 300) return;
    if (r.statusCode == 401 || r.statusCode == 403) {
      throw const SyncException('WebDAV 账号或密码不对（HTTP 401）');
    }
    if (r.statusCode == 404) {
      throw const SyncException('WebDAV 路径不存在（HTTP 404）');
    }
    if (r.statusCode == 507) {
      throw const SyncException('网盘空间不足（HTTP 507）');
    }
    throw SyncException('WebDAV 返回 HTTP ${r.statusCode}');
  }
}
