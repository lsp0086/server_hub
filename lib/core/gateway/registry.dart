import 'dart:convert';
import 'dart:io';

import 'hub_paths.dart';

/// provider 注册表：决定顶部标签的顺序与自定义 provider 的存在。
///
/// 固定项永远按 nim_server → commandcode_server → opencode_server 排在最前，
/// 其后是用户用「+」新增的自定义 OpenAI provider。
class ProviderEntry {
  ProviderEntry({
    required this.id,
    required this.kind,
    required this.name,
  });

  final String id;

  /// nim / commandcode / opencode / openai
  final String kind;

  String name;

  bool get isBuiltin => id == 'nim' || id == 'commandcode' || id == 'opencode';

  Map<String, dynamic> toJson() => {'id': id, 'kind': kind, 'name': name};

  static ProviderEntry fromJson(Map<String, dynamic> j) => ProviderEntry(
        id: j['id'].toString(),
        kind: j['kind']?.toString() ?? 'openai',
        name: j['name']?.toString() ?? j['id'].toString(),
      );
}

class HubRegistry {
  HubRegistry({required this.providers});

  final List<ProviderEntry> providers;

  static List<ProviderEntry> defaultBuiltins() => [
        ProviderEntry(id: 'nim', kind: 'nim', name: 'nim_server'),
        ProviderEntry(
          id: 'commandcode',
          kind: 'commandcode',
          name: 'commandcode_server',
        ),
        ProviderEntry(id: 'opencode', kind: 'opencode', name: 'opencode_server'),
      ];

  static Future<HubRegistry> load() async {
    final builtins = defaultBuiltins();
    final custom = <ProviderEntry>[];
    try {
      final file = File(HubPaths.registryFile);
      if (await file.exists()) {
        final json = jsonDecode(await file.readAsString());
        if (json is Map && json['providers'] is List) {
          for (final raw in json['providers'] as List) {
            if (raw is! Map) continue;
            final entry = ProviderEntry.fromJson(raw.cast<String, dynamic>());
            if (entry.isBuiltin) {
              // 固定项的名称允许改，但 id/kind 与顺序以代码为准
              for (final b in builtins) {
                if (b.id == entry.id) b.name = entry.name;
              }
            } else {
              custom.add(entry);
            }
          }
        }
      }
    } catch (_) {}
    return HubRegistry(providers: [...builtins, ...custom]);
  }

  Future<void> save() async {
    await HubPaths.ensureDataDirs();
    final file = File(HubPaths.registryFile);
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'version': 1,
        'providers': providers.map((p) => p.toJson()).toList(),
      }),
    );
  }

  /// 新自定义 provider 的 id：custom-1、custom-2 …
  String nextCustomId() {
    var i = 1;
    while (providers.any((p) => p.id == 'custom-$i')) {
      i++;
    }
    return 'custom-$i';
  }

  /// 下一个可用端口：内置 8000/8001/8002，自定义从 8003 起。
  int nextCustomPort(Set<int> used) {
    var port = 8003;
    while (used.contains(port)) {
      port++;
    }
    return port;
  }
}
