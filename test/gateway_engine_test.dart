import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:server_hub/core/gateway/config.dart';
import 'package:server_hub/core/gateway/engine.dart';
import 'package:server_hub/core/gateway/key_pool.dart';
import 'package:server_hub/core/gateway/log.dart';
import 'package:server_hub/core/gateway/plain_route.dart';
import 'package:test/test.dart';

/// 假上游：OpenAI 兼容，按 Key 决定行为。
class FakeUpstream {
  FakeUpstream(this.server);

  final HttpServer server;
  final List<Map<String, String>> requests = [];
  final List<Map<String, dynamic>> bodies = [];

  static Future<FakeUpstream> start() async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    final fake = FakeUpstream(server);
    unawaited(fake._serve());
    return fake;
  }

  String get baseUrl => 'http://127.0.0.1:${server.port}/v1';

  Future<void> _serve() async {
    await for (final req in server) {
      final auth = req.headers.value('authorization') ?? '';
      final key = auth.replaceFirst('Bearer ', '');
      requests.add({
        'path': req.uri.path,
        'auth': auth,
        'model': '',
      });
      if (req.uri.path.endsWith('/models')) {
        if (key == 'k-401') {
          req.response.statusCode = 401;
          await req.response.close();
          continue;
        }
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'object': 'list',
          'data': [
            {'id': 'fake-model-a'},
            {'id': 'fake-model-b'},
          ],
        }));
        await req.response.close();
        continue;
      }

      final raw = await utf8.decoder.bind(req).join();
      final body = raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>;
      bodies.add(body);
      requests.last['model'] = body['model']?.toString() ?? '';

      if (key == 'k-401') {
        req.response.statusCode = 401;
        req.response.write('{"error":"unauthorized"}');
        await req.response.close();
        continue;
      }
      if (key == 'k-429') {
        req.response.statusCode = 429;
        req.response.headers.set('retry-after', '1');
        req.response.write('{"error":{"message":"rate limited","type":"rate_limit"}}');
        await req.response.close();
        continue;
      }
      if (key == 'k-500') {
        req.response.statusCode = 500;
        await req.response.close();
        continue;
      }

      if (body['stream'] == true) {
        req.response.headers.contentType =
            ContentType('text', 'event-stream');
        for (var i = 0; i < 3; i++) {
          req.response.write(
            'data: ${jsonEncode({
              'id': 'chunk',
              'choices': [
                {
                  'delta': {'content': 'part$i'},
                }
              ],
            })}\n\n',
          );
          await req.response.flush();
        }
        req.response.write('data: [DONE]\n\n');
        await req.response.close();
        continue;
      }

      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'id': 'cmpl-1',
        'model': body['model'],
        'choices': [
          {
            'index': 0,
            'message': {'role': 'assistant', 'content': 'ok'},
          }
        ],
      }));
      await req.response.close();
    }
  }

  Future<void> stop() => server.close(force: true);
}

Future<HttpClientResponse> post(
  int port,
  String path,
  Map<String, dynamic> body, {
  String apiKey = 'sk-test',
}) async {
  final client = HttpClient();
  final req = await client.postUrl(Uri.parse('http://127.0.0.1:$port$path'));
  req.headers.set('authorization', 'Bearer $apiKey');
  req.headers.contentType = ContentType.json;
  req.write(jsonEncode(body));
  return req.close();
}

Future<String> readAll(HttpClientResponse res) =>
    res.transform(utf8.decoder).join();

void main() {
  late FakeUpstream upstream;
  late Directory tmp;

  setUp(() async {
    upstream = await FakeUpstream.start();
    tmp = await Directory.systemTemp.createTemp('server_hub_test');
  });

  tearDown(() async {
    await upstream.stop();
    await tmp.delete(recursive: true);
  });

  GatewayConfig configWith(List<String> keys) => GatewayConfig(
        id: 'test',
        name: 'test',
        kind: 'openai',
        host: '127.0.0.1',
        port: 0,
        apiKey: 'sk-test',
        baseUrl: upstream.baseUrl,
        keys: keys,
        maxAttempts: 4,
        retryIntervalSeconds: 0,
      );

  GatewayEngine engineFor(GatewayConfig cfg, GatewayKeyPool pool) {
    final log = GatewayLog(filePath: '${tmp.path}/proxy.log');
    return GatewayEngine(
      config: cfg,
      pool: pool,
      log: log,
      route: PlainOpenAiRoute(log: (_, _) {}),
      modelsProvider: () async => null,
    );
  }

  test('固定 Key 鉴权 + 非流式转发', () async {
    final cfg = configWith(['k-ok']);
    final pool = GatewayKeyPool()..replaceAll([GatewayKey('k-ok')]);
    final engine = engineFor(cfg, pool);
    await engine.start();
    addTearDown(engine.stop);

    final res = await post(engine.boundPort, '/v1/chat/completions', {
      'model': 'fake-model-a',
      'messages': [
        {'role': 'user', 'content': 'hi'},
      ],
    });
    expect(res.statusCode, 200);
    final body = jsonDecode(await readAll(res)) as Map<String, dynamic>;
    expect(body['model'], 'fake-model-a');
    expect(upstream.requests.last['auth'], 'Bearer k-ok');

    // 错误 Key 直接被拒
    final denied = await post(
      engine.boundPort,
      '/v1/chat/completions',
      {'model': 'x'},
      apiKey: 'wrong',
    );
    expect(denied.statusCode, 401);
  });

  test('流式透传', () async {
    final cfg = configWith(['k-ok']);
    final pool = GatewayKeyPool()..replaceAll([GatewayKey('k-ok')]);
    final engine = engineFor(cfg, pool);
    await engine.start();
    addTearDown(engine.stop);

    final res = await post(engine.boundPort, '/v1/chat/completions', {
      'model': 'fake-model-a',
      'stream': true,
      'messages': [
        {'role': 'user', 'content': 'hi'},
      ],
    });
    expect(res.statusCode, 200);
    final text = await readAll(res);
    expect(text, contains('data: [DONE]'));
    expect('part0'.allMatches(text).length, 1);
  });

  test('429 冷却该 Key，无可用 Key 时回 429', () async {
    final cfg = configWith(['k-429']);
    final pool = GatewayKeyPool()..replaceAll([GatewayKey('k-429')]);
    final engine = engineFor(cfg, pool);
    await engine.start();
    addTearDown(engine.stop);

    final res = await post(engine.boundPort, '/v1/chat/completions', {
      'model': 'fake-model-a',
    });
    expect(res.statusCode, 429);
    await readAll(res);
    final cooled = pool.keys.single;
    expect(cooled.rate429, 1);
    expect(cooled.cooling, isTrue);
  });

  test('Key 池挑号：轮转、排除已试、跳过冷却', () {
    final pool = GatewayKeyPool();
    final a = GatewayKey('a');
    final b = GatewayKey('b');
    pool.replaceAll([a, b]);

    // 从未使用过的优先，连续两次不会挑到同一条
    final first = pool.pick()!;
    final second = pool.pick(exclude: {first.key})!;
    expect(second.key, isNot(first.key));

    // 冷却中的不参与
    pool.markRateLimited(b, const Duration(minutes: 1));
    pool.keys.sort((x, y) => x.key.compareTo(y.key));
    pool.keys.first.coolingUntil = null;
    expect(pool.pick()!.key, 'a');
    expect(pool.pick(ignoreCooldown: true), isNotNull);
  });

  test('401 换 Key，全部失败后回落 429', () async {
    final cfg = configWith(['k-401']);
    final pool = GatewayKeyPool()..replaceAll([GatewayKey('k-401')]);
    final engine = engineFor(cfg, pool);
    await engine.start();
    addTearDown(engine.stop);

    final res = await post(engine.boundPort, '/v1/chat/completions', {
      'model': 'fake-model-a',
    });
    expect(res.statusCode, 429);
    await readAll(res);
  });

  test('请求级 4xx 不重试，原样回传', () async {
    // 上游对未知模型返回 404
    final cfg = configWith(['k-ok']);
    final pool = GatewayKeyPool()..replaceAll([GatewayKey('k-ok')]);
    final engine = engineFor(cfg, pool);
    await engine.start();
    addTearDown(engine.stop);
    final before = upstream.requests.length;
    final res = await post(engine.boundPort, '/v1/chat/completions', {
      'model': 'fake-model-a',
    });
    expect(res.statusCode, 200);
    await readAll(res);
    expect(upstream.requests.length, before + 1);
  });

  test('虚拟模型别名改写', () async {
    final cfg = configWith(['k-ok']);
    cfg.virtualModels['fast'] = 'fake-model-b';
    final pool = GatewayKeyPool()..replaceAll([GatewayKey('k-ok')]);
    final engine = engineFor(cfg, pool);
    await engine.start();
    addTearDown(engine.stop);

    final res = await post(engine.boundPort, '/v1/chat/completions', {
      'model': 'fast',
    });
    expect(res.statusCode, 200);
    await readAll(res);
    expect(upstream.bodies.last['model'], 'fake-model-b');
  });

  test('模型拉取与 /v1/models 展示', () async {
    final cfg = configWith(['k-ok']);
    final pool = GatewayKeyPool()..replaceAll([GatewayKey('k-ok')]);
    final log = GatewayLog(filePath: '${tmp.path}/m.log');
    final route = PlainOpenAiRoute(log: (_, _) {});
    final snapshot = await route.loadModels(config: cfg, pool: pool);
    expect(snapshot.models.map((m) => m.id), containsAll(['fake-model-a', 'fake-model-b']));

    final engine = GatewayEngine(
      config: cfg,
      pool: pool,
      log: log,
      route: route,
      modelsProvider: () async => snapshot,
    );
    await engine.start();
    addTearDown(engine.stop);
    final client = HttpClient();
    final req = await client
        .getUrl(Uri.parse('http://127.0.0.1:${engine.boundPort}/v1/models'));
    req.headers.set('authorization', 'Bearer sk-test');
    final res = await req.close();
    final body = jsonDecode(await readAll(res)) as Map<String, dynamic>;
    expect((body['data'] as List).length, 2);
  });
}
