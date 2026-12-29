import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:server_hub/core/gateway/config.dart';
import 'package:server_hub/core/gateway/hub_paths.dart';
import 'package:server_hub/services/gateway_controller.dart';

/// opencode 登录态账号（auth.json）默认带入，但用户可以在 hub 里移除：
/// 删除记录写进 config.opencodeDisabled，重新读取/重启后不会自己回来；
/// 「恢复账号」清掉记录后又能全部出现。
void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('server_hub_accounts');
    HubPaths.rootOverride = tmp.path;
    await Directory(HubPaths.providerDir('opencode')).create(recursive: true);
    final auth = File('${tmp.path}/auth.json');
    await auth.writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'google': {'type': 'api', 'key': 'AIza-test-google-key'},
        'github-copilot': {'type': 'oauth', 'access': 'ghu_test_copilot_token'},
      }),
    );
    final cfg = GatewayConfig(
      id: 'opencode',
      name: 'opencode_server',
      kind: 'opencode',
      port: 8123,
      apiKey: 'sk-hub-test',
      opencodeAuthPath: auth.path,
      // 测试不联网：关掉自动刷新（也就不会去拉 models.dev 目录）
      autoRefreshModels: false,
    );
    await cfg.save(HubPaths.providerConfig('opencode'));
  });

  tearDown(() async {
    HubPaths.rootOverride = null;
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  Future<GatewayController> boot() async {
    final c = GatewayController(
      configPath: HubPaths.providerConfig('opencode'),
    );
    await c.init();
    return c;
  }

  test('登录态账号默认带入，可移除且不会自己回来，也能恢复', () async {
    var c = await boot();
    expect(c.pool.keys.map((k) => k.provider).toSet(), {
      'google',
      'github-copilot',
    });
    expect(c.pool.keys.every((k) => k.source == 'opencode'), isTrue);

    final google = c.pool.keys.firstWhere((k) => k.provider == 'google');
    await c.removeKey(google);
    expect(c.pool.length, 1);
    expect(c.config.opencodeDisabled.length, 1);
    // 只记 provider:hash，不落明文 Key
    expect(c.config.opencodeDisabled.single, startsWith('google:'));
    expect(c.config.opencodeDisabled.single.contains('AIza'), isFalse);
    c.dispose();

    // 重新像重启那样加载：删掉的账号不该回来
    c = await boot();
    expect(c.pool.length, 1);
    expect(c.pool.keys.single.provider, 'github-copilot');

    await c.restoreOpencodeAccounts();
    expect(c.pool.length, 2);
    expect(c.config.opencodeDisabled, isEmpty);
    c.dispose();
  });

  test('清空会连登录态账号一起清掉', () async {
    final c = await boot();
    expect(c.pool.length, 2);
    await c.clearKeys();
    expect(c.pool.length, 0);
    expect(c.config.opencodeDisabled.length, 2);
    c.dispose();
  });

  test('Key 归属写错时按前缀纠正：zen Key 放进 copilot 也会归到 opencode', () async {
    var c = await boot();
    // 用户实际踩过的坑：oc_sk_ 开头的 zen Key 被加到了 github-copilot 名下，
    // 于是 opencode 模型一直报「没有可用于 opencode 的 Key」。
    final r = await c.addKeysFromText(
      'oc_sk_zenkey123456',
      provider: 'github-copilot',
    );
    expect(r.added, 1);
    expect(r.corrected, hasLength(1));
    expect(c.pool.keys.any((k) => k.provider == 'opencode'), isTrue);
    expect(c.config.opencodeAccounts['opencode'], contains('oc_sk_zenkey123456'));
    expect(
      c.config.opencodeAccounts['github-copilot'],
      isNot(contains('oc_sk_zenkey123456')),
    );
    c.dispose();

    // 老配置里已经写错的归属，重新加载时也自动改过来并落盘
    final cfg = GatewayConfig.fromJson(
      jsonDecode(await File(HubPaths.providerConfig('opencode')).readAsString())
          as Map<String, dynamic>,
    );
    cfg.opencodeAccounts['github-copilot'] = ['oc_sk_legacy_key'];
    cfg.opencodeAccounts.remove('opencode');
    await cfg.save(HubPaths.providerConfig('opencode'));

    c = await boot();
    expect(c.pool.keys.any((k) => k.provider == 'opencode'), isTrue);
    expect(
      c.config.opencodeAccounts['github-copilot'],
      isNot(contains('oc_sk_legacy_key')),
    );
    c.dispose();
  });
}
