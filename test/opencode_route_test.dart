import 'dart:convert';
import 'dart:io';

import 'package:server_hub/core/gateway/config.dart';
import 'package:server_hub/core/gateway/key_pool.dart';
import 'package:server_hub/core/gateway/opencode_route.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('server_hub_oc');
  });

  tearDown(() async {
    await tmp.delete(recursive: true);
  });

  GatewayConfig baseConfig() => GatewayConfig(
        id: 'opencode',
        name: 'opencode_server',
        kind: 'opencode',
        host: '127.0.0.1',
        port: 0,
        apiKey: 'sk-test',
      );

  test('按 opencode 源码方式构建请求：自定义 provider 走 baseURL + Bearer', () async {
    final configPath = '${tmp.path}/opencode.jsonc';
    await File(configPath).writeAsString('''
{
  // opencode 的支持注释的配置
  "provider": {
    "mylocal": {
      "npm": "@ai-sdk/openai-compatible",
      "options": { "baseURL": "http://127.0.0.1:9999/v1" },
      "models": { "local-a": { "name": "Local A" } }
    }
  }
}
''');
    final authPath = '${tmp.path}/auth.json';
    await File(authPath).writeAsString(jsonEncode({
      'mylocal': {'type': 'api', 'key': 'local-key'},
    }));

    final route = OpenCodeRoute(log: (_, _) {}, authPath: authPath);
    await route.reload(configPath: configPath);

    expect(route.providerOf('mylocal/local-a'), 'mylocal');
    expect(route.providerOf('local-a'), isNull);

    final target = await route.build(
      config: baseConfig(),
      key: GatewayKey('pool-key', provider: 'mylocal'),
      model: 'mylocal/local-a',
      body: {
        'model': 'mylocal/local-a',
        'messages': [
          {'role': 'user', 'content': 'hi'},
        ],
      },
      clientPath: '/v1/chat/completions',
    );
    expect(target.url.toString(), 'http://127.0.0.1:9999/v1/chat/completions');
    expect(target.headers['Authorization'], 'Bearer pool-key');
    expect(target.body['model'], 'local-a');
  });

  test('google 走 Gemini 的 OpenAI 兼容端点', () async {
    final configPath = '${tmp.path}/opencode.jsonc';
    await File(configPath).writeAsString('{}');
    final authPath = '${tmp.path}/auth.json';
    await File(authPath).writeAsString(jsonEncode({
      'google': {'type': 'api', 'key': 'g-key'},
    }));
    final route = OpenCodeRoute(log: (_, _) {}, authPath: authPath);
    await route.reload(configPath: configPath);

    final target = await route.build(
      config: baseConfig(),
      key: GatewayKey('g-pool', provider: 'google'),
      model: 'google/gemini-2.5-flash',
      body: {'model': 'google/gemini-2.5-flash'},
      clientPath: '/v1/chat/completions',
    );
    expect(
      target.url.toString(),
      'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
    );
    expect(target.body['model'], 'gemini-2.5-flash');
  });

  test('copilot 按源码固定 header 构建请求', () async {
    final authPath = '${tmp.path}/auth.json';
    await File(authPath).writeAsString(jsonEncode({
      'github-copilot': {
        'type': 'oauth',
        'refresh': 'gho_fake',
        'access': 'gho_fake',
      },
    }));
    final route = OpenCodeRoute(log: (_, _) {}, authPath: authPath);
    await route.reload();

    // 换成假的 token 交换，避免测试依赖 GitHub 网络
    final seen = <String, String>{};
    route.tokenExchange = (url, headers) async {
      seen.addAll(headers);
      expect(url.path, '/copilot_internal/v2/token');
      return {
        'token': 'copilot-token',
        'expires_at':
            DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000,
        'endpoints': {'api': 'https://api.githubcopilot.com/'},
      };
    };

    expect(route.providerOf('github-copilot/gpt-5'), 'github-copilot');
    final target = await route.build(
      config: baseConfig(),
      key: GatewayKey('gho_fake', provider: 'github-copilot'),
      model: 'github-copilot/gpt-5',
      body: {
        'model': 'github-copilot/gpt-5',
        'messages': [
          {
            'role': 'user',
            'content': [
              {
                'type': 'image_url',
                'image_url': {'url': 'data:image/png;base64,AA=='},
              },
            ],
          },
        ],
      },
      clientPath: '/v1/chat/completions',
    );

    expect(seen['Authorization'], 'token gho_fake');
    expect(target.url.toString(), 'https://api.githubcopilot.com/chat/completions');
    expect(target.headers['Authorization'], 'Bearer copilot-token');
    expect(target.headers['Copilot-Integration-Id'], 'vscode-chat');
    expect(target.headers['Editor-Version'], 'vscode/1.104.1');
    expect(target.headers['Editor-Plugin-Version'], 'copilot-chat/0.31.0');
    expect(target.headers['Copilot-Vision-Request'], 'true');
    expect(target.body['model'], 'gpt-5');

    // 第二次直接命中缓存，不再交换
    var calls = 0;
    route.tokenExchange = (url, headers) async {
      calls++;
      return null;
    };
    await route.build(
      config: baseConfig(),
      key: GatewayKey('gho_fake', provider: 'github-copilot'),
      model: 'github-copilot/gpt-5',
      body: {'model': 'github-copilot/gpt-5'},
      clientPath: '/v1/chat/completions',
    );
    expect(calls, 0);
  });

  test('token 交换失败时明确报错，不把 GitHub token 当上游 Key', () async {
    final authPath = '${tmp.path}/auth.json';
    await File(authPath).writeAsString(jsonEncode({
      'github-copilot': {'type': 'oauth', 'refresh': 'gho_x', 'access': 'gho_x'},
    }));
    final route = OpenCodeRoute(log: (_, _) {}, authPath: authPath);
    route.tokenExchange = (url, headers) async => null;
    await route.reload();
    await expectLater(
      route.build(
        config: baseConfig(),
        key: GatewayKey('gho_x', provider: 'github-copilot'),
        model: 'github-copilot/gpt-5',
        body: {'model': 'github-copilot/gpt-5'},
        clientPath: '/v1/chat/completions',
      ),
      throwsA(isA<StateError>()),
    );
  });
}
