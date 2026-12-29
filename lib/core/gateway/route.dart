import 'dart:convert';
import 'dart:io';

import 'config.dart';
import 'key_pool.dart';
import 'models.dart';

/// 构造好的上游请求：URL、header、body 都由引擎按各家协议重新拼，
/// 不是把客户端原始请求原样反代。
class RouteTarget {
  RouteTarget({
    required this.url,
    required this.headers,
    required this.body,
    this.streamFrom = 'body',
    this.note = '',
  });

  final Uri url;
  final Map<String, String> headers;
  final Map<String, dynamic> body;
  final String streamFrom;
  final String note;

  @override
  String toString() => '[${url.host}${url.path}] $note';
}

/// 上游返回的原始响应（流式时 body 是字节流）。
class UpstreamResponse {
  UpstreamResponse({
    required this.status,
    required this.headers,
    required this.body,
    required this.isStream,
    required this.request,
  });

  final int status;
  final Map<String, String> headers;
  final Stream<List<int>> body;
  final bool isStream;
  final RouteTarget request;

  String get contentType => headers['content-type'] ?? '';

  bool get sse => contentType.contains('text/event-stream');
}

/// 引擎调用的路由抽象：两种实现（自定义 OpenAI / opencode）。
abstract class GatewayRoute {
  /// 上游模型清单。
  Future<GatewayModelSnapshot> loadModels({
    required GatewayConfig config,
    required GatewayKeyPool pool,
  });

  /// 按客户端 model + 账号构造上游请求。
  Future<RouteTarget> build({
    required GatewayConfig config,
    required GatewayKey key,
    required String model,
    required Map<String, dynamic> body,
    required String clientPath,
  });

  /// 该模型属于哪个上游 provider（用于挑账号），自定义 provider 返回 null。
  String? providerOf(String model);

  Map<String, String> get debugSummary;
}

/// 简单 HTTP 工具：不依赖 package:http，直接用 dart:io。
class HttpTool {
  HttpTool._();

  static Future<HttpClient> _client({Duration? timeout}) async {
    final client = HttpClient()
      ..connectionTimeout = timeout ?? const Duration(seconds: 20);
    return client;
  }

  static Future<Map<String, dynamic>?> getJson(
    Uri url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final client = await _client();
    try {
      final req = await client.getUrl(url);
      headers.forEach(req.headers.set);
      final res = await req.close().timeout(timeout);
      final text = await res.transform(utf8.decoder).join();
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      final decoded = _decodeJson(text);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static Future<Map<String, dynamic>?> postJson(
    Uri url, {
    Map<String, String> headers = const {},
    Object? body,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final client = await _client();
    try {
      final req = await client.postUrl(url);
      headers.forEach(req.headers.set);
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(body is String ? body : _encodeJson(body));
      }
      final res = await req.close().timeout(timeout);
      final text = await res.transform(utf8.decoder).join();
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      final decoded = _decodeJson(text);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static dynamic _decodeJson(String text) {
    try {
      return jsonDecode(text);
    } catch (_) {
      return null;
    }
  }
}

String _encodeJson(Object? v) => jsonEncode(v);
