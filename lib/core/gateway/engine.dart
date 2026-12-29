import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'config.dart';
import 'key_pool.dart';
import 'log.dart';
import 'models.dart';
import 'route.dart';

/// 新引擎（opencode_server / 自定义 OpenAI provider）共用的 HTTP 代理服务。
///
/// 客户端只说 OpenAI 协议；发往上游的请求由 [GatewayRoute] 按各家规则重新
/// 构造（URL / header / 鉴权 / model 改写），不是原样反代。
class GatewayEngine {
  GatewayEngine({
    required this.config,
    required this.pool,
    required this.log,
    required this.route,
    this.modelsProvider,
    this.onUsage,
  });

  final GatewayConfig config;
  final GatewayKeyPool pool;
  final GatewayLog log;
  final GatewayRoute route;

  /// 服务端 /v1/models 用：由控制器提供缓存好的模型列表。
  final Future<GatewayModelSnapshot?> Function()? modelsProvider;

  /// 请求结束时回调（界面上刷新统计）。
  final void Function()? onUsage;

  HttpServer? _server;

  int total = 0;
  int success = 0;
  int failed = 0;
  int retried = 0;
  int active = 0;
  DateTime? _startedAt;

  bool get isRunning => _server != null;

  /// 实际监听端口（配置里写 0 时由系统分配）。
  int get boundPort => _server?.port ?? config.port;
  String get address => 'http://${config.host}:$boundPort/v1';
  Duration? get uptime =>
      _startedAt == null ? null : DateTime.now().difference(_startedAt!);

  Future<void> start() async {
    if (_server != null) return;
    final server = await HttpServer.bind(config.host, config.port, shared: false);
    _server = server;
    _startedAt = DateTime.now();
    unawaited(_accept(server));
  }

  Future<void> stop() async {
    final s = _server;
    _server = null;
    await s?.close(force: true);
  }

  Future<void> _accept(HttpServer server) async {
    await for (final req in server) {
      unawaited(_handle(req));
    }
  }

  int get _maxConcurrent => config.maxConcurrentRequests <= 0
      ? 64
      : config.maxConcurrentRequests;

  Future<void> _handle(HttpRequest req) async {
    final started = DateTime.now();
    total++;

    // CORS / 预检
    if (req.method == 'OPTIONS') {
      _cors(req.response);
      req.response.statusCode = 204;
      await req.response.close();
      return;
    }

    final path = req.uri.path;

    if (path == '/health' || path == '/') {
      await _json(req.response, 200, {
        'status': 'ok',
        'provider': config.id,
        'running': isRunning,
      });
      return;
    }

    if (!_authorized(req)) {
      await _json(req.response, 401, {
        'error': {
          'message': 'invalid api key',
          'type': 'invalid_request_error',
          'code': 'invalid_api_key',
        },
      });
      return;
    }

    if (path == '/local/stats') {
      await _json(req.response, 200, stats());
      return;
    }

    if (path.endsWith('/models') && req.method == 'GET') {
      final snapshot = await modelsProvider?.call();
      final models = snapshot?.models ?? const <GatewayModel>[];
      await _json(req.response, 200, {
        'object': 'list',
        'data': models
            .map((m) => {
                  'id': m.id,
                  'object': 'model',
                  'owned_by': m.provider.isEmpty ? config.id : m.provider,
                  'name': m.name,
                })
            .toList(),
      });
      return;
    }

    if (req.method != 'POST') {
      await _json(req.response, 405, {
        'error': {'message': 'method not allowed', 'type': 'invalid_request_error'},
      });
      return;
    }

    final allowed = RegExp(
      r'/(chat/completions|completions|responses|embeddings|messages)$',
    ).hasMatch(path);
    if (!allowed) {
      await _json(req.response, 404, {
        'error': {
          'message': 'unknown endpoint $path',
          'type': 'invalid_request_error',
        },
      });
      return;
    }

    if (active >= _maxConcurrent) {
      await _json(req.response, 429, {
        'error': {
          'message': 'too many concurrent requests (queue full)',
          'type': 'rate_limit_error',
        },
      });
      return;
    }

    active++;
    try {
      await _proxy(req, started);
    } catch (e) {
      log.error('代理异常: $e');
      try {
        if (!req.response.headers.chunkedTransferEncoding &&
            req.response.statusCode == HttpStatus.ok) {
          await _json(req.response, 502, {
            'error': {'message': 'proxy error: $e', 'type': 'proxy_error'},
          });
        }
      } catch (_) {}
      failed++;
    } finally {
      active--;
      onUsage?.call();
    }
  }

  void _cors(HttpResponse res) {
    res.headers.set('Access-Control-Allow-Origin', '*');
    res.headers.set('Access-Control-Allow-Headers', '*');
    res.headers.set('Access-Control-Allow-Methods', 'GET,POST,OPTIONS');
  }

  bool _authorized(HttpRequest req) {
    final expected = config.apiKey;
    if (expected.isEmpty) return true;
    final auth = req.headers.value('authorization') ?? '';
    final bearer = auth.toLowerCase().startsWith('bearer ')
        ? auth.substring(7).trim()
        : '';
    final apiKey = req.headers.value('x-api-key') ?? '';
    return bearer == expected || apiKey == expected;
  }

  Future<void> _json(HttpResponse res, int status, Object body) async {
    final bytes = utf8.encode(jsonEncode(body));
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    _cors(res);
    res.headers.contentLength = bytes.length;
    res.add(bytes);
    await res.close();
  }

  Future<Map<String, dynamic>> _readBody(HttpRequest req) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in req) {
      builder.add(chunk);
      if (builder.length > 64 * 1024 * 1024) break;
    }
    final text = utf8.decode(builder.takeBytes(), allowMalformed: true);
    if (text.trim().isEmpty) return {};
    final decoded = jsonDecode(text);
    return decoded is Map<String, dynamic> ? decoded : {};
  }

  bool _stream(Map<String, dynamic> body) => body['stream'] == true;

  Future<void> _proxy(HttpRequest req, DateTime started) async {
    Map<String, dynamic> body;
    try {
      body = await _readBody(req);
    } catch (e) {
      await _json(req.response, 400, {
        'error': {'message': 'invalid json body: $e', 'type': 'invalid_request_error'},
      });
      failed++;
      return;
    }

    final clientModel = body['model']?.toString() ?? '';
    if (clientModel.isEmpty) {
      await _json(req.response, 400, {
        'error': {'message': 'model is required', 'type': 'invalid_request_error'},
      });
      failed++;
      return;
    }
    final model = config.resolveAlias(clientModel);
    final provider = route.providerOf(model);
    final stream = _stream(body);

    final attempts = config.maxAttempts <= 0 ? 1 : config.maxAttempts;
    final tried = <String>{};
    Object? lastError;
    String? lastFailure;
    int? lastFailureStatus;
    var didRetry = false;

    for (var i = 0; i < attempts; i++) {
      final key = pool.pick(provider: provider, exclude: tried);
      if (key == null) {
        lastError = _noKeyHint(provider);
        break;
      }
      tried.add(key.key);

      RouteTarget target;
      try {
        target = await route.build(
          config: config,
          key: key,
          model: model,
          body: body,
          clientPath: req.uri.path,
        );
      } catch (e) {
        lastError = e;
        pool.markFailure(key, cooldown: const Duration(seconds: 30), reason: '$e');
        log.error('构造上游请求失败 ${key.masked}: $e');
        didRetry = true;
        continue;
      }

      AttemptResult result;
      try {
        result = await _send(target, stream: stream);
      } catch (e) {
        lastError = e;
        pool.markFailure(key, cooldown: const Duration(seconds: 10), reason: '$e');
        log.warn('上游请求异常 ${key.masked} ${target.note}: $e');
        didRetry = true;
        if (config.retryIntervalSeconds > 0) {
          await Future<void>.delayed(Duration(seconds: config.retryIntervalSeconds));
        }
        continue;
      }

      final status = result.status;
      if (status >= 200 && status < 300) {
        pool.markSuccess(key);
        success++;
        if (didRetry) retried++;
        _logRequest(req, model, key, status, started, retried: didRetry, note: target.note);
        await _writeSuccess(req.response, result);
        return;
      }

      // 失败：判断能不能换 Key 重试
      final failureBody = result.errorText;
      result.dispose();

      if (status == 429) {
        pool.markRateLimited(
          key,
          _cooldownFromRetryAfter(result.headers) ??
              const Duration(seconds: 60),
          'rate limit',
        );
        log.warn('429 限流 ${key.masked} ${target.note}：换 Key 重试');
        didRetry = true;
        if (config.retryIntervalSeconds > 0) {
          await Future<void>.delayed(Duration(seconds: config.retryIntervalSeconds));
        }
        lastError = 'rate limited';
        lastFailure = failureBody;
        lastFailureStatus = status;
        continue;
      }
      if (status == 401 || status == 403) {
        pool.markFailure(
          key,
          cooldown: const Duration(minutes: 10),
          reason: 'unauthorized',
        );
        log.warn('$status 鉴权失败 ${key.masked}：冷却 10 分钟后换 Key');
        didRetry = true;
        lastError = 'unauthorized';
        continue;
      }
      if (status >= 500) {
        pool.markFailure(key, cooldown: const Duration(seconds: 5), reason: 'upstream $status');
        log.warn('$status 上游错误 ${key.masked}：换 Key 重试');
        didRetry = true;
        lastError = 'upstream $status';
        if (config.retryIntervalSeconds > 0) {
          await Future<void>.delayed(Duration(seconds: config.retryIntervalSeconds));
        }
        continue;
      }

      // 其余 4xx：请求本身有问题，换 Key 也一样，直接回传上游错误
      failed++;
      _logRequest(req, model, key, status, started, retried: didRetry, note: target.note);
      await _json(req.response, status, _errorOrUpstream(failureBody));
      return;
    }

    failed++;
    log.error('请求失败（已尝试 ${tried.length} 个 Key）：$lastError');
    // 上游自己给了具体原因（例如 zen 的 FreeUsageLimitError）就原样回传，
    // 别用一句笼统的 rate_limit_error 把真正的原因盖掉。
    if (lastFailure != null && lastFailure.trim().isNotEmpty) {
      await _json(
        req.response,
        lastFailureStatus ?? 429,
        _errorOrUpstream(lastFailure),
      );
      return;
    }
    await _json(req.response, 429, {
      'error': {
        'message': 'all keys exhausted or cooling down: $lastError',
        'type': 'rate_limit_error',
      },
    });
  }

  /// 挑不到 Key 时给一句能照着修的话，而不是干巴巴的 no available key。
  String _noKeyHint(String? provider) {
    final want = provider ?? config.id;
    final mine = pool.keys.where((k) => (k.provider ?? config.id) == want).toList();
    if (mine.isNotEmpty) {
      // 有 Key 全在冷却：通常是上一轮 429/401 把它们一起打进了冷却
      return '$want 的 ${mine.length} 个 Key 都在冷却中（上一轮被上游限流或鉴权失败），稍等再试';
    }
    final have = <String, int>{};
    for (final k in pool.keys) {
      final p = k.provider ?? config.id;
      have[p] = (have[p] ?? 0) + 1;
    }
    final detail = have.isEmpty
        ? 'Key 池是空的'
        : '池里现有 ${have.entries.map((e) => '${e.key}×${e.value}').join('、')}';
    final extra = provider == null
        ? ''
        : '；$want 的模型只能用 provider=$want 的 Key';
    return '没有可用于 $want 的 Key（$detail）$extra';
  }

  Duration? _cooldownFromRetryAfter(Map<String, String> headers) {
    final raw = headers['retry-after'];
    if (raw == null) return null;
    final secs = int.tryParse(raw);
    if (secs != null) return Duration(seconds: secs.clamp(1, 3600));
    return null;
  }

  Map<String, dynamic> _errorOrUpstream(String? text) {
    if (text != null && text.isNotEmpty) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map<String, dynamic>) {
          if (decoded.containsKey('error')) return decoded;
          return {'error': decoded};
        }
        return {
          'error': {'message': decoded.toString(), 'type': 'upstream_error'},
        };
      } catch (_) {
        return {
          'error': {'message': text, 'type': 'upstream_error'},
        };
      }
    }
    return {
      'error': {'message': 'upstream error', 'type': 'upstream_error'},
    };
  }

  void _logRequest(
    HttpRequest req,
    String model,
    GatewayKey key,
    int status,
    DateTime started, {
    required bool retried,
    String note = '',
  }) {
    final ms = DateTime.now().difference(started).inMilliseconds;
    final prefix = retried ? '重试后成功' : '完成';
    log.info(
      '$prefix ${req.method} ${req.uri.path} model=$model key=${key.masked} '
      'status=$status ${ms}ms ${note.isEmpty ? '' : '[$note]'}',
    );
  }

  Future<AttemptResult> _send(RouteTarget target, {required bool stream}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
    final idle = Duration(
      seconds: stream ? config.streamIdleSeconds : config.nonStreamIdleSeconds,
    );
    try {
      final req = await client.postUrl(target.url);
      target.headers.forEach(req.headers.set);
      final bodyBytes = utf8.encode(jsonEncode(target.body));
      req.headers.contentLength = bodyBytes.length;
      req.add(bodyBytes);
      final res = await req.close().timeout(idle);

      final headers = <String, String>{};
      res.headers.forEach((name, values) {
        headers[name.toLowerCase()] = values.join(',');
      });

      if (res.statusCode >= 200 && res.statusCode < 300) {
        final isSse = (headers['content-type'] ?? '').contains('text/event-stream');
        if (stream || isSse) {
          final idleTimeout = Duration(
            seconds: config.streamIdleSeconds <= 0
                ? 120
                : config.streamIdleSeconds,
          );
          final controller = StreamController<List<int>>();
          unawaited(() async {
            Timer? idleTimer;
            void reset() {
              idleTimer?.cancel();
              idleTimer = Timer(idleTimeout, () {
                try {
                  res.detachSocket().then((s) => s.destroy(), onError: (_) {});
                } catch (_) {}
                if (!controller.isClosed) {
                  controller.addError(TimeoutException('stream idle'));
                  controller.close();
                }
              });
            }

            reset();
            try {
              await for (final chunk in res) {
                reset();
                if (controller.isClosed) break;
                controller.add(chunk);
              }
            } catch (e) {
              if (!controller.isClosed) controller.addError(e);
            } finally {
              idleTimer?.cancel();
              if (!controller.isClosed) await controller.close();
            }
          }());
          return AttemptResult(
            status: res.statusCode,
            headers: headers,
            stream: controller.stream,
            isStream: true,
            dispose: () {
              client.close(force: true);
            },
          );
        }

        final bytes = await res.fold<List<int>>(
          <int>[],
          (acc, chunk) => acc..addAll(chunk),
        );
        return AttemptResult(
          status: res.statusCode,
          headers: headers,
          stream: Stream.value(bytes),
          isStream: false,
          dispose: () {
            client.close(force: true);
          },
        );
      }

      // 失败：读完错误体
      final text = await res
          .transform(utf8.decoder)
          .join()
          .timeout(idle, onTimeout: () => '');
      return AttemptResult(
        status: res.statusCode,
        headers: headers,
        stream: Stream.value(utf8.encode(text)),
        isStream: false,
        errorText: text,
        dispose: () {
          client.close(force: true);
        },
      );
    } catch (e) {
      client.close(force: true);
      rethrow;
    }
  }

  Future<void> _writeSuccess(HttpResponse out, AttemptResult result) async {
    out.statusCode = result.status;
    _cors(out);
    final ct = result.headers['content-type'];
    if (ct != null) {
      try {
        out.headers.set('content-type', ct);
      } catch (_) {}
    }
    if (!result.isStream) {
      final bytes = await result.stream.fold<List<int>>(
        <int>[],
        (acc, chunk) => acc..addAll(chunk),
      );
      out.headers.contentLength = bytes.length;
      out.add(bytes);
      await out.close();
      result.dispose();
      return;
    }
    await out.flush();
    try {
      await for (final chunk in result.stream) {
        out.add(chunk);
        await out.flush();
      }
    } catch (e) {
      log.warn('下行流中断: $e');
    } finally {
      try {
        await out.close();
      } catch (_) {}
      result.dispose();
    }
  }

  Map<String, dynamic> stats() => {
        'provider': config.id,
        'running': isRunning,
        'uptimeSeconds': uptime?.inSeconds ?? 0,
        'requests': {
          'total': total,
          'success': success,
          'failed': failed,
          'retried': retried,
          'active': active,
        },
        'keys': {
          'total': pool.length,
          'cooling': pool.keys.where((k) => k.cooling).length,
        },
        'route': route.debugSummary,
      };
}

class AttemptResult {
  AttemptResult({
    required this.status,
    required this.headers,
    required this.stream,
    required this.isStream,
    required this.dispose,
    this.errorText,
  });

  final int status;
  final Map<String, String> headers;
  final Stream<List<int>> stream;
  final bool isStream;
  final String? errorText;
  final void Function() dispose;
}
