import 'dart:convert';
import 'dart:io';

import 'config.dart';
import 'key_pool.dart';
import 'models.dart';
import 'route.dart';

/// opencode 登录态里的一条账号（只读）。
class OpenCodeAccount {
  OpenCodeAccount({
    required this.provider,
    required this.type,
    required this.secret,
    this.label = '',
  });

  final String provider;

  /// oauth / key / api
  final String type;
  final String secret;
  final String label;
}

/// 按 Key 前缀猜它属于哪个 opencode provider。
///
/// 归属写错是很容易踩的坑：`oc_sk_` 开头的 zen Key 放进 github-copilot，
/// 结果就是「池里明明有一个 Key，但 opencode 模型说没有可用 Key」。
String? detectOpencodeProvider(String secret) {
  final s = secret.trim();
  if (s.isEmpty) return null;
  if (s.startsWith('oc_sk_') || s.startsWith('oc_')) return 'opencode';
  if (s.startsWith('ghu_') || s.startsWith('gho_') || s.startsWith('ghp_')) {
    return 'github-copilot';
  }
  if (s.startsWith('AIza')) return 'google';
  if (s.startsWith('sk-ant-')) return 'anthropic';
  return null;
}

/// 读 opencode 的 auth.json 与 models.dev 目录缓存。
///
/// 请求构造跟着 opencode 源码走：不同 provider 有自己的 baseURL、鉴权方式
/// 和 header 约定（github-copilot 需要拿 GitHub OAuth token 换 Copilot token，
/// Google 走 Gemini 的 OpenAI 兼容端点，opencode zen 走自己的网关），
/// 这里按 provider 逐个适配，而不是把请求原样反代给某一个上游。
class OpenCodeCatalog {
  OpenCodeCatalog._();

  /// 读 auth.json：provider → 账号。
  static Future<Map<String, List<OpenCodeAccount>>> readAuth(
    String path,
  ) async {
    final out = <String, List<OpenCodeAccount>>{};
    try {
      final file = File(path);
      if (!await file.exists()) return out;
      final json = jsonDecode(await file.readAsString());
      if (json is! Map) return out;
      for (final entry in json.entries) {
        final provider = entry.key.toString();
        final value = entry.value;
        if (value is! Map) continue;
        final type = value['type']?.toString() ?? '';
        final secret = value['key']?.toString() ??
            value['access']?.toString() ??
            value['refresh']?.toString() ??
            '';
        if (secret.isEmpty) continue;
        out[provider] = [
          OpenCodeAccount(provider: provider, type: type, secret: secret),
        ];
      }
    } catch (_) {}
    return out;
  }

  /// models.dev 目录缓存：provider → (api, npm, models)。
  static Future<Map<String, dynamic>> readModelsDev(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return {};
      final json = jsonDecode(await file.readAsString());
      return json is Map ? json.cast<String, dynamic>() : {};
    } catch (_) {
      return {};
    }
  }

  /// 读 opencode.jsonc 里用户自定义的 provider（去掉注释后当 JSON 解析）。
  static Future<Map<String, dynamic>> readConfigProviders(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return {};
      final raw = await file.readAsString();
      final json = jsonDecode(_stripJsonComments(raw));
      if (json is! Map) return {};
      final providers = json['provider'];
      return providers is Map ? providers.cast<String, dynamic>() : {};
    } catch (_) {
      return {};
    }
  }

  static String _stripJsonComments(String src) {
    final out = StringBuffer();
    var inString = false;
    var escape = false;
    var i = 0;
    while (i < src.length) {
      final ch = src[i];
      if (inString) {
        out.write(ch);
        if (escape) {
          escape = false;
        } else if (ch == '\\') {
          escape = true;
        } else if (ch == '"') {
          inString = false;
        }
        i++;
        continue;
      }
      if (ch == '"') {
        inString = true;
        out.write(ch);
        i++;
        continue;
      }
      if (ch == '/' && i + 1 < src.length) {
        final next = src[i + 1];
        if (next == '/') {
          while (i < src.length && src[i] != '\n') {
            i++;
          }
          continue;
        }
        if (next == '*') {
          i += 2;
          while (i + 1 < src.length && !(src[i] == '*' && src[i + 1] == '/')) {
            i++;
          }
          i += 2;
          continue;
        }
      }
      out.write(ch);
      i++;
    }
    // 去掉尾逗号
    return out.toString().replaceAll(RegExp(r',\s*([}\]])'), r'$1');
  }
}

class _CopilotToken {
  _CopilotToken(this.token, this.endpoint, this.expiresAt);

  final String token;
  final String endpoint;
  final DateTime expiresAt;

  bool get valid => expiresAt.isAfter(DateTime.now().add(const Duration(minutes: 5)));
}

/// opencode 路由：按 provider 构造请求。
class OpenCodeRoute implements GatewayRoute {
  OpenCodeRoute({
    required this.log,
    required this.authPath,
    this.catalogPath = '',
  });

  final void Function(String level, String message) log;
  final String authPath;

  /// hub 自己维护的 models.dev 目录副本（存在时优先于 opencode 的缓存）。
  final String catalogPath;

  /// Copilot token 交换（可替换，便于测试或换用别的 GitHub 代理）。
  Future<Map<String, dynamic>?> Function(
    Uri url,
    Map<String, String> headers,
  ) tokenExchange = (url, headers) =>
      HttpTool.getJson(url, headers: headers);

  Map<String, List<OpenCodeAccount>> _auth = {};
  Map<String, dynamic> _catalog = {};
  Map<String, dynamic> _userProviders = {};

  final Map<String, _CopilotToken> _copilotTokens = {};

  static const _copilotFallbackBase = 'https://api.githubcopilot.com';
  static const _copilotEditorVersion = 'vscode/1.104.1';
  static const _copilotPluginVersion = 'copilot-chat/0.31.0';
  static const _copilotUserAgent = 'GitHubCopilotChat/0.31.0';
  /// Copilot 的 models 接口目前用新版本号；老版本号会被拒。
  static const _copilotModelsApiVersion = '2026-08-01';

  @override
  Map<String, String> get debugSummary => {
        'opencode 登录态': authPath,
        'provider': _auth.keys.join(', '),
      };

  Future<void> reload({String? modelsCachePath, String? configPath}) async {
    _auth = await OpenCodeCatalog.readAuth(authPath);
    if (modelsCachePath != null) {
      _catalog = await OpenCodeCatalog.readModelsDev(modelsCachePath);
    }
    // hub 自己抓的目录更新：有就用它（opencode 的缓存可能是几个月前的）。
    if (catalogPath.isNotEmpty) {
      final fresh = await OpenCodeCatalog.readModelsDev(catalogPath);
      if (fresh.isNotEmpty) _catalog = fresh;
    }
    if (configPath != null) {
      _userProviders = await OpenCodeCatalog.readConfigProviders(configPath);
    }
    if (_auth.isEmpty) {
      log('warn', '未读到 opencode 登录态（$authPath）：在 opencode 里登录后重启服务即可');
    } else {
      log('info', '已读取 opencode 登录态：${_auth.keys.join(', ')}');
    }
  }

  Map<String, List<OpenCodeAccount>> get accounts => _auth;

  /// 从 models.dev 拉一份最新目录，写到 hub 自己的副本（不动 opencode 的缓存）。
  ///
  /// opencode 自己的 models.json 可能好几个月没更新，新上架的模型（比如 zen 的
  /// hy4 系列）只在线上目录里，所以这里单独抓一份、优先使用。
  Future<int> refreshCatalog() async {
    final json = await HttpTool.getJson(
      Uri.parse('https://models.dev/api.json'),
      timeout: const Duration(seconds: 60),
    );
    if (json == null || json.isEmpty) {
      log('warn', 'models.dev 目录拉取失败（网络或超时）');
      return 0;
    }
    if (catalogPath.isNotEmpty) {
      try {
        final file = File(catalogPath);
        await file.parent.create(recursive: true);
        await file.writeAsString(jsonEncode(json));
      } catch (e) {
        log('warn', '模型目录写入失败：$e');
      }
    }
    _catalog = json;
    log('info', 'models.dev 目录已更新：${json.length} 个 provider');
    return json.length;
  }

  bool get hasCatalog => _catalog.isNotEmpty;

  /// 该 provider 在 models.dev 里的 baseURL。
  String _apiOf(String provider) {
    final entry = _catalog[provider];
    if (entry is Map && entry['api'] is String) {
      final api = entry['api'] as String;
      if (api.startsWith('http')) return api;
    }
    switch (provider) {
      case 'opencode':
        return 'https://opencode.ai/zen/v1';
      case 'google':
        return 'https://generativelanguage.googleapis.com/v1beta/openai';
      case 'github-copilot':
        return _copilotFallbackBase;
    }
    final user = _userProviders[provider];
    if (user is Map) {
      final options = user['options'];
      if (options is Map && options['baseURL'] is String) {
        return options['baseURL'] as String;
      }
    }
    return '';
  }

  @override
  String? providerOf(String model) {
    final slash = model.indexOf('/');
    if (slash <= 0) return null;
    final provider = model.substring(0, slash);
    if (_catalog.containsKey(provider) ||
        _userProviders.containsKey(provider) ||
        _auth.containsKey(provider)) {
      return provider;
    }
    return null;
  }

  String _upstreamModel(String model) {
    final provider = providerOf(model);
    if (provider == null) return model;
    return model.substring(provider.length + 1);
  }

  @override
  Future<GatewayModelSnapshot> loadModels({
    required GatewayConfig config,
    required GatewayKeyPool pool,
  }) async {
    final models = <GatewayModel>[];
    final notes = <String>[];
    final enabled = config.opencodeProviders.isEmpty
        ? _auth.keys.toList()
        : config.opencodeProviders;

    for (final provider in enabled) {
      final providerModels = <GatewayModel>[];
      // 1) 有账号就带上账号拉线上真实列表；zen 的 /models 是公开的，没账号也拉
      final accounts = pool.forProvider(provider);
      final publicList = provider == 'opencode';
      if (accounts.isNotEmpty || publicList) {
        try {
          providerModels.addAll(
            await _fetchLiveModels(
              provider,
              accounts.isEmpty ? '' : accounts.first.key,
            ),
          );
          if (providerModels.isEmpty) {
            notes.add('$provider 线上模型列表为空，回落到目录');
          }
        } catch (e) {
          notes.add('$provider 线上模型拉取失败: $e');
        }
      }
      // 2) 回落到 models.dev 目录
      if (providerModels.isEmpty) {
        final entry = _catalog[provider];
        final rawModels = entry is Map ? entry['models'] : null;
        if (rawModels is Map) {
          for (final e in rawModels.entries) {
            final m = e.value;
            if (m is! Map) continue;
            final id = (m['id'] ?? e.key).toString();
            final limit = m['limit'];
            final cost = m['cost'];
            providerModels.add(
              GatewayModel(
                id: '$provider/$id',
                provider: provider,
                upstreamId: id,
                name: (m['name'] ?? id).toString(),
                context: limit is Map ? (limit['context'] as num?)?.toInt() ?? 0 : 0,
                free: _isFree(id, cost),
              ),
            );
          }
        }
      }
      if (providerModels.isEmpty) {
        notes.add('$provider 没有可用模型（未登录或无目录）');
      }
      models.addAll(providerModels);
      notes.add('$provider: ${providerModels.length} 个模型');
    }

    if (models.isEmpty) {
      return GatewayModelSnapshot(
        models: const [],
        refreshedAt: DateTime.now(),
        error: '没有任何可用模型：先登录 opencode（或在该页补充 Key）',
        notes: notes,
      );
    }
    return GatewayModelSnapshot(
      models: models,
      refreshedAt: DateTime.now(),
      notes: notes,
    );
  }

  bool _isFree(String id, Object? cost) {
    if (id.contains('free')) return true;
    if (cost is Map) {
      final input = cost['input'];
      final output = cost['output'];
      if (input is num && output is num) return input == 0 && output == 0;
    }
    return false;
  }

  Future<List<GatewayModel>> _fetchLiveModels(
    String provider,
    String secret,
  ) async {
    switch (provider) {
      case 'github-copilot':
        final token = await _ensureCopilotToken(secret);
        if (token == null) return const [];
        final json = await HttpTool.getJson(
          Uri.parse('${token.endpoint}/models'),
          headers: {
            'Authorization': 'Bearer ${token.token}',
            'User-Agent': _copilotUserAgent,
            'Copilot-Integration-Id': 'vscode-chat',
            'Editor-Version': _copilotEditorVersion,
            'Editor-Plugin-Version': _copilotPluginVersion,
            'X-GitHub-Api-Version': _copilotModelsApiVersion,
          },
        );
        final data = json?['data'];
        if (data is! List) return const [];
        final out = <GatewayModel>[];
        for (final item in data) {
          if (item is! Map) continue;
          if (item['model_picker_enabled'] == false) continue;
          final id = item['id']?.toString() ?? '';
          if (id.isEmpty || id == 'auto') continue;
          final caps = item['capabilities'];
          final type = caps is Map ? caps['type']?.toString() : null;
          if (type != null && type != 'chat') continue;
          var context = 0;
          if (caps is Map && caps['limits'] is Map) {
            final limits = caps['limits'] as Map;
            final maxContext = limits['max_context_window_tokens'];
            if (maxContext is num) context = maxContext.toInt();
          }
          out.add(
            GatewayModel(
              id: '$provider/$id',
              provider: provider,
              upstreamId: id,
              name: item['name']?.toString() ?? id,
              context: context,
            ),
          );
        }
        out.sort((a, b) => a.upstreamId.compareTo(b.upstreamId));
        return out;
      case 'opencode':
        final base = _apiOf('opencode');
        final json = await HttpTool.getJson(
          Uri.parse('$base/models'),
          headers: {
            if (secret.isNotEmpty) 'Authorization': 'Bearer $secret',
          },
        );
        final data = json?['data'] ?? json?['models'];
        if (data is! List) return const [];
        final out = <GatewayModel>[];
        for (final item in data) {
          final id = item is Map ? item['id']?.toString() ?? '' : '';
          if (id.isEmpty) continue;
          out.add(
            GatewayModel(
              id: '$provider/$id',
              provider: provider,
              upstreamId: id,
              name: item is Map ? item['name']?.toString() ?? id : id,
              free: _isFree(id, item is Map ? item['cost'] : null),
            ),
          );
        }
        return out;
      case 'google':
        // Gemini 的 OpenAI 兼容端点：GET {base}/models 需要 Bearer API Key，
        // 拿到的 id 形如 models/gemini-3.5-flash，去掉前缀再拼 provider/。
        final base = _apiOf('google');
        if (base.isEmpty) return const [];
        final json = await HttpTool.getJson(
          Uri.parse('$base/models'),
          headers: {'Authorization': 'Bearer $secret'},
        );
        final data = json?['data'] ?? json?['models'];
        if (data is! List) return const [];
        final out = <GatewayModel>[];
        for (final item in data) {
          if (item is! Map) continue;
          var id = item['id']?.toString() ?? item['name']?.toString() ?? '';
          if (id.startsWith('models/')) id = id.substring(7);
          if (id.isEmpty) continue;
          out.add(
            GatewayModel(
              id: '$provider/$id',
              provider: provider,
              upstreamId: id,
              name: item['display_name']?.toString() ?? id,
              free: _isFree(id, item['cost']),
            ),
          );
        }
        out.sort((a, b) => a.upstreamId.compareTo(b.upstreamId));
        return out;
      default:
        // opencode.jsonc 里自定义的 provider：有 baseURL 就按 OpenAI 兼容拉一次。
        final base = _apiOf(provider);
        if (base.isEmpty) return const [];
        final json = await HttpTool.getJson(
          Uri.parse('$base/models'),
          headers: {'Authorization': 'Bearer $secret'},
        );
        final data = json?['data'];
        if (data is! List) return const [];
        final out = <GatewayModel>[];
        for (final item in data) {
          if (item is! Map) continue;
          final id = item['id']?.toString() ?? '';
          if (id.isEmpty) continue;
          out.add(
            GatewayModel(
              id: '$provider/$id',
              provider: provider,
              upstreamId: id,
              name: item['name']?.toString() ?? id,
              free: _isFree(id, item['cost']),
            ),
          );
        }
        out.sort((a, b) => a.upstreamId.compareTo(b.upstreamId));
        return out;
    }
  }

  Future<_CopilotToken?> _ensureCopilotToken(String githubToken) async {
    final cached = _copilotTokens[githubToken];
    if (cached != null && cached.valid) return cached;

    // opencode 走的是 GitHub OAuth → Copilot token 交换。
    final json = await tokenExchange(
      Uri.parse('https://api.github.com/copilot_internal/v2/token'),
      {
        'Authorization': 'token $githubToken',
        'Accept': 'application/json',
        'User-Agent': _copilotUserAgent,
        'Editor-Version': _copilotEditorVersion,
        'Editor-Plugin-Version': _copilotPluginVersion,
        'X-GitHub-Api-Version': '2025-04-01',
      },
    );
    if (json == null || json['token'] == null) {
      log('error', 'GitHub Copilot token 交换失败（账号 ${_mask(githubToken)}）');
      return null;
    }
    var endpoint = _copilotFallbackBase;
    final endpoints = json['endpoints'];
    if (endpoints is Map && endpoints['api'] is String) {
      endpoint = (endpoints['api'] as String).replaceAll(RegExp(r'/+$'), '');
    }
    final exp = json['expires_at'];
    final expiresAt = exp is num
        ? DateTime.fromMillisecondsSinceEpoch(exp.toInt() * 1000)
        : DateTime.now().add(const Duration(minutes: 25));
    final token = _CopilotToken(json['token'].toString(), endpoint, expiresAt);
    _copilotTokens[githubToken] = token;
    return token;
  }

  String _mask(String k) =>
      k.length <= 10 ? k : '${k.substring(0, 6)}…${k.substring(k.length - 4)}';

  @override
  Future<RouteTarget> build({
    required GatewayConfig config,
    required GatewayKey key,
    required String model,
    required Map<String, dynamic> body,
    required String clientPath,
  }) async {
    final provider = providerOf(model);
    if (provider == null) {
      throw StateError('模型 $model 不属于任何 opencode provider（用 provider/model 形式）');
    }
    final upstreamModel = _upstreamModel(model);
    final base = _apiOf(provider);
    if (base.isEmpty) {
      throw StateError('provider $provider 没有可用 baseURL');
    }

    final path = _pathFor(clientPath);
    final headers = <String, String>{'Content-Type': 'application/json'};

    switch (provider) {
      case 'github-copilot':
        final token = await _ensureCopilotToken(key.key);
        if (token == null) {
          throw StateError('Copilot token 交换失败');
        }
        headers.addAll({
          'Authorization': 'Bearer ${token.token}',
          'Copilot-Integration-Id': 'vscode-chat',
          'Editor-Version': _copilotEditorVersion,
          'Editor-Plugin-Version': _copilotPluginVersion,
          'User-Agent': _copilotUserAgent,
          'X-GitHub-Api-Version': '2025-04-01',
          'X-Initiator': 'user',
          'Openai-Intent': 'conversation-panel',
        });
        if (_hasImage(body)) headers['Copilot-Vision-Request'] = 'true';
        return RouteTarget(
          url: Uri.parse('${token.endpoint}$path'),
          headers: headers,
          body: _withModel(body, upstreamModel),
          note: 'copilot ${token.endpoint}',
        );
      case 'google':
        headers['Authorization'] = 'Bearer ${key.key}';
        return RouteTarget(
          url: Uri.parse('$base$path'),
          headers: headers,
          body: _withModel(body, upstreamModel),
          note: 'gemini openai-compat',
        );
      case 'opencode':
        headers['Authorization'] = 'Bearer ${key.key}';
        return RouteTarget(
          url: Uri.parse('$base$path'),
          headers: headers,
          body: _withModel(body, upstreamModel),
          note: 'opencode zen',
        );
      default:
        headers['Authorization'] = 'Bearer ${key.key}';
        config.headers.forEach((k, v) => headers[k] = v);
        return RouteTarget(
          url: Uri.parse('$base$path'),
          headers: headers,
          body: _withModel(body, upstreamModel),
          note: 'custom($provider)',
        );
    }
  }

  String _pathFor(String clientPath) {
    final p = clientPath.replaceAll(RegExp(r'/v1(?=/)'), '');
    if (p.startsWith('/chat/completions')) return '/chat/completions';
    if (p.startsWith('/completions')) return '/chat/completions';
    if (p.startsWith('/models')) return '/models';
    return p;
  }

  bool _hasImage(Map<String, dynamic> body) {
    final messages = body['messages'];
    if (messages is! List) return false;
    for (final m in messages) {
      if (m is! Map) continue;
      final content = m['content'];
      if (content is List) {
        for (final part in content) {
          if (part is Map && part['type'] == 'image_url') return true;
        }
      }
    }
    return false;
  }

  Map<String, dynamic> _withModel(Map<String, dynamic> body, String model) {
    final out = Map<String, dynamic>.from(body);
    out['model'] = model;
    return out;
  }
}
