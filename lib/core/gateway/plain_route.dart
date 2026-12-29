import 'config.dart';
import 'key_pool.dart';
import 'models.dart';
import 'route.dart';

/// 自定义 OpenAI 兼容 provider 的路由：
/// baseURL + Bearer Key，请求体只做 model 解析与别名改写，其余原样交给上游。
class PlainOpenAiRoute implements GatewayRoute {
  PlainOpenAiRoute({required this.log});

  final void Function(String level, String message) log;

  @override
  Map<String, String> get debugSummary => const {};

  /// baseURL 可能是 https://host/v1 或 https://host/v1/chat/completions。
  Uri _endpoint(String baseUrl, String clientPath) {
    var base = baseUrl.trim();
    if (base.isEmpty) throw StateError('未配置上游 Base URL');
    if (!base.startsWith('http')) base = 'https://$base';
    final uri = Uri.parse(base);
    final path = clientPath.replaceFirst(RegExp(r'^/v1(?=/)'), '');
    var basePath = uri.path.replaceAll(RegExp(r'/+$'), '');
    if (basePath.endsWith('/chat/completions') ||
        basePath.endsWith('/completions') ||
        basePath.endsWith('/responses') ||
        basePath.endsWith('/embeddings')) {
      return uri.replace(path: basePath);
    }
    return uri.replace(path: '$basePath$path');
  }

  String _pathOf(String baseUrl, String clientPath) {
    final basePath = Uri.parse(baseUrl).path.replaceAll(RegExp(r'/+$'), '');
    if (basePath.endsWith('/chat/completions') ||
        basePath.endsWith('/completions') ||
        basePath.endsWith('/responses') ||
        basePath.endsWith('/embeddings')) {
      return basePath;
    }
    return clientPath;
  }

  @override
  String? providerOf(String model) => null;

  @override
  Future<GatewayModelSnapshot> loadModels({
    required GatewayConfig config,
    required GatewayKeyPool pool,
  }) async {
    final notes = <String>[];
    final out = <GatewayModel>[];
    final key = pool.keys.isEmpty ? null : pool.keys.first.key;
    if (key != null && config.baseUrl.trim().isNotEmpty) {
      try {
        final uri = _endpoint(config.baseUrl, '/v1/models')
            .replace(queryParameters: const {});
        final json = await HttpTool.getJson(
          uri,
          headers: {
            'Authorization': 'Bearer $key',
            ...config.headers,
          },
        );
        final data = json?['data'] ?? json?['models'];
        if (data is List) {
          for (final item in data) {
            if (item is Map) {
              final id = item['id']?.toString() ?? '';
              if (id.isEmpty) continue;
              out.add(
                GatewayModel(
                  id: id,
                  provider: '',
                  upstreamId: id,
                  name: item['name']?.toString() ?? id,
                  context: (item['context_length'] as num?)?.toInt() ??
                      (item['context_window'] as num?)?.toInt() ??
                      0,
                ),
              );
            } else if (item is String) {
              out.add(
                GatewayModel(id: item, provider: '', name: item),
              );
            }
          }
        } else {
          notes.add('上游 /models 未返回可用列表，改用手工登记的模型');
        }
      } catch (e) {
        notes.add('拉取模型失败: $e');
      }
    } else if (key == null) {
      notes.add('Key 池为空，只展示手工登记的模型');
    }

    for (final id in config.extraModels) {
      final model = id.trim();
      if (model.isEmpty) continue;
      if (out.any((m) => m.id == model)) continue;
      out.add(GatewayModel(id: model, provider: '', name: model));
    }
    out.sort((a, b) => a.id.compareTo(b.id));

    return GatewayModelSnapshot(
      models: out,
      refreshedAt: DateTime.now(),
      error: out.isEmpty ? '没有可用模型：填入 Base URL 与 Key 后重试，或手工登记模型' : null,
      notes: notes,
    );
  }

  @override
  Future<RouteTarget> build({
    required GatewayConfig config,
    required GatewayKey key,
    required String model,
    required Map<String, dynamic> body,
    required String clientPath,
  }) async {
    final path = _pathOf(config.baseUrl, clientPath);
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Authorization': 'Bearer ${key.key}',
    };
    config.headers.forEach((k, v) => headers[k] = v);
    return RouteTarget(
      url: _endpoint(config.baseUrl, clientPath),
      headers: headers,
      body: {...body, 'model': model},
      note: path,
    );
  }
}
