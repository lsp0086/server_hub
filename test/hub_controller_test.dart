import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:server_hub/core/gateway/config.dart';
import 'package:server_hub/core/gateway/hub_paths.dart';
import 'package:server_hub/core/gateway/key_pool.dart';
import 'package:server_hub/core/gateway/registry.dart';
import 'package:server_hub/services/gateway_controller.dart';

/// 假上游：/v1/models + /v1/chat/completions
Future<HttpServer> startFakeUpstream() async {
  final server = await HttpServer.bind('127.0.0.1', 0);
  server.listen((req) async {
    await req.drain<void>();
    if (req.uri.path.endsWith('/models')) {
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'data': [
          {'id': 'up-model'},
        ],
      }));
    } else {
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'id': 'x',
        'model': 'up-model',
        'choices': [
          {
            'index': 0,
            'message': {'role': 'assistant', 'content': 'hi'},
          }
        ],
      }));
    }
    await req.response.close();
  });
  return server;
}

void main() {
  late Directory tmp;
  late HttpServer upstream;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('server_hub_ctrl');
    HubPaths.rootOverride = tmp.path;
    upstream = await startFakeUpstream();
  });

  tearDown(() async {
    HubPaths.rootOverride = null;
    await upstream.close(force: true);
    await tmp.delete(recursive: true);
  });

  test('注册表：固定三项在前，自定义追加在后', () async {
    final fresh = await HubRegistry.load();
    expect(
      fresh.providers.map((p) => p.name).toList(),
      ['nim_server', 'commandcode_server', 'opencode_server'],
    );

    fresh.providers.add(ProviderEntry(id: 'custom-1', kind: 'openai', name: 'my-api'));
    await fresh.save();

    final again = await HubRegistry.load();
    expect(again.providers.length, 4);
    expect(again.providers.last.name, 'my-api');
    expect(again.nextCustomId(), 'custom-2');
    expect(again.nextCustomPort({8003, 8004}), 8005);
    expect(File(HubPaths.registryFile).existsSync(), isTrue);
  });

  test('GatewayController：读配置 → 加 Key → 起服务 → 对外可用 → 停服务', () async {
    final configPath = HubPaths.providerConfig('custom-1');
    await Directory(HubPaths.providerDir('custom-1')).create(recursive: true);
    final cfg = GatewayConfig(
      id: 'custom-1',
      name: 'my-api',
      kind: 'openai',
      host: '127.0.0.1',
      port: 0,
      apiKey: 'sk-hub-test',
      baseUrl: 'http://127.0.0.1:${upstream.port}/v1',
    );
    await File(configPath).writeAsString(jsonEncode(cfg.toJson()));

    final ctrl = GatewayController(configPath: configPath);
    await ctrl.init();
    expect(ctrl.name, 'my-api');
    final before = ctrl.keysCount;
    final added = await ctrl.addKeysFromText('upstream-key');
    expect(added.added, 1);
    expect(ctrl.keysCount, before + 1);

    await ctrl.startService();
    expect(ctrl.serviceRunning, isTrue);

    final client = HttpClient();
    final req = await client.postUrl(
      Uri.parse('http://127.0.0.1:${ctrl.engine.boundPort}/v1/chat/completions'),
    );
    req.headers.set('authorization', 'Bearer sk-hub-test');
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({
      'model': 'up-model',
      'messages': [
        {'role': 'user', 'content': 'hi'},
      ],
    }));
    final res = await req.close();
    final body = jsonDecode(await res.transform(utf8.decoder).join()) as Map;
    expect(res.statusCode, 200);
    expect(body['model'], 'up-model');
    expect(ctrl.address, startsWith('http://127.0.0.1:'));

    await ctrl.stopService();
    expect(ctrl.serviceRunning, isFalse);
    client.close(force: true);
  });

  test('GatewayConfig 端口/Key 落盘后重载不丢', () async {
    final path = '${tmp.path}/providers/x/config.json';
    await Directory('${tmp.path}/providers/x').create(recursive: true);
    final cfg = GatewayConfig(
      id: 'x',
      name: 'X',
      kind: 'openai',
      port: 8010,
      apiKey: 'sk-x',
      baseUrl: 'https://api.example.com/v1',
      extraModels: ['m1'],
    );
    cfg.virtualModels['alias'] = 'm1';
    await File(path).writeAsString(jsonEncode(cfg.toJson()));

    final loaded = await GatewayConfig.load(path, id: 'x');
    expect(loaded!.port, 8010);
    expect(loaded.baseUrl, 'https://api.example.com/v1');
    expect(loaded.extraModels, ['m1']);
    expect(loaded.virtualModels['alias'], 'm1');
    expect(GatewayKeyPool().length, 0);
  });
}
