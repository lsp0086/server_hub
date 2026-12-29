import 'dart:convert';
import 'dart:io';

/// 一个 provider 自己的配置（opencode_server / 自定义 OpenAI provider 共用）。
///
/// 内置的 nim_server、commandcode_server 继续用它们各自的 AppConfig，
/// 这里的 GatewayConfig 只服务新引擎。
class GatewayConfig {
  GatewayConfig({
    required this.id,
    required this.name,
    required this.kind,
    this.host = '127.0.0.1',
    required this.port,
    required this.apiKey,
    this.baseUrl = '',
    this.upstreamPath = '',
    Map<String, String>? headers,
    List<String>? keys,
    List<String>? extraModels,
    this.opencodeAuthPath = '',
    List<String>? opencodeProviders,
    Map<String, List<String>>? opencodeAccounts,
    List<String>? opencodeDisabled,
    this.maxAttempts = 10,
    this.retryIntervalSeconds = 1,
    this.switchKeyOnRetry = true,
    this.maxConcurrentRequests = 64,
    this.maxInFlightPerKey = 1,
    this.streamIdleSeconds = 120,
    this.nonStreamIdleSeconds = 180,
    this.autoRefreshModels = true,
    this.refreshIntervalSeconds = 300,
    Map<String, String>? virtualModels,
    this.switchAlias = 'switch',
    Map<String, List<String>>? switchOptionsByAlias,
    Map<String, int>? switchActiveByAlias,
    this.createdAt = '',
  })  : headers = headers ?? <String, String>{},
        keys = keys ?? <String>[],
        extraModels = extraModels ?? <String>[],
        opencodeProviders = opencodeProviders ??
            <String>['github-copilot', 'google', 'opencode'],
        opencodeAccounts = opencodeAccounts ?? <String, List<String>>{},
        opencodeDisabled = opencodeDisabled ?? <String>[],
        virtualModels = virtualModels ?? <String, String>{},
        switchOptionsByAlias =
            switchOptionsByAlias ?? <String, List<String>>{},
        switchActiveByAlias =
            switchActiveByAlias ?? <String, int>{};

  /// 'opencode' | 'openai'
  String kind;
  String id;
  String name;
  String host;
  int port;

  /// 对客户端暴露的固定 Key
  String apiKey;

  /// 自定义 OpenAI provider 的上游 Base URL（例如 https://api.example.com/v1）。
  String baseUrl;

  /// 上游路径覆盖（默认自动：baseUrl 以 /v1 结尾时用 /chat/completions）。
  String upstreamPath;

  /// 附加到上游请求的固定 header（Authorization 由 Key 池生成）。
  Map<String, String> headers;

  /// 自定义 provider 的 Key 池（每行一个）。
  List<String> keys;

  /// 上游不提供 /models 时手工登记的模型 id（每行一个）。
  List<String> extraModels;

  /// opencode 登录态文件路径（留空 = 自动探测）。
  String opencodeAuthPath;

  /// 启用的 opencode provider。
  List<String> opencodeProviders;

  /// 额外账号：provider → key 列表（opencode 登录态之外的补充）。
  Map<String, List<String>> opencodeAccounts;

  /// 用户在 hub 里移除掉的 opencode 登录态账号，记 `provider:hash`（不存明文）。
  /// 登录态本身只读，删掉的账号靠这张表记住，重新读取时不会再冒出来。
  List<String> opencodeDisabled;

  int maxAttempts;
  int retryIntervalSeconds;
  bool switchKeyOnRetry;
  int maxConcurrentRequests;
  int maxInFlightPerKey;
  int streamIdleSeconds;
  int nonStreamIdleSeconds;
  bool autoRefreshModels;
  int refreshIntervalSeconds;

  Map<String, String> virtualModels;
  String switchAlias;
  Map<String, List<String>> switchOptionsByAlias;
  Map<String, int> switchActiveByAlias;

  String createdAt;

  bool get isOpencode => kind == 'opencode';

  List<String> get switchOptions =>
      switchOptionsByAlias[switchAlias] ?? const <String>[];

  List<String> optionsOf(String alias) =>
      switchOptionsByAlias[alias] ?? const <String>[];

  int activeIndexOf(String alias) => switchActiveByAlias[alias] ?? 0;

  bool isSwitchable(String alias) => optionsOf(alias).length >= 2;

  String get switchTarget => virtualModels[switchAlias] ?? '';

  void flipSwitch([String? alias]) {
    final a = alias ?? switchAlias;
    final options = switchOptionsByAlias[a];
    if (options == null || options.length < 2) return;
    final idx = (switchActiveByAlias[a]! + 1) % options.length;
    switchActiveByAlias[a] = idx;
    virtualModels[a] = options[idx];
  }

  /// 别名 → 真实模型；未命中别名时返回原值。
  String resolveAlias(String model) => virtualModels[model] ?? model;

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'id': id,
        'name': name,
        'host': host,
        'port': port,
        'apiKey': apiKey,
        'baseUrl': baseUrl,
        'upstreamPath': upstreamPath,
        'headers': headers,
        'keys': keys,
        'extraModels': extraModels,
        'opencodeAuthPath': opencodeAuthPath,
        'opencodeProviders': opencodeProviders,
        'opencodeAccounts': opencodeAccounts,
        'opencodeDisabled': opencodeDisabled,
        'maxAttempts': maxAttempts,
        'retryIntervalSeconds': retryIntervalSeconds,
        'switchKeyOnRetry': switchKeyOnRetry,
        'maxConcurrentRequests': maxConcurrentRequests,
        'maxInFlightPerKey': maxInFlightPerKey,
        'streamIdleSeconds': streamIdleSeconds,
        'nonStreamIdleSeconds': nonStreamIdleSeconds,
        'autoRefreshModels': autoRefreshModels,
        'refreshIntervalSeconds': refreshIntervalSeconds,
        'virtualModels': virtualModels,
        'switchAlias': switchAlias,
        'switchOptionsByAlias': switchOptionsByAlias,
        'switchActiveByAlias': switchActiveByAlias,
        'createdAt': createdAt,
      };

  static GatewayConfig fromJson(Map<String, dynamic> json, {String? id}) {
    List<String> strList(dynamic v) =>
        v is List ? v.map((e) => e.toString()).toList() : <String>[];
    final cfg = GatewayConfig(
      id: id ?? json['id']?.toString() ?? 'provider',
      name: json['name']?.toString() ?? 'provider',
      kind: json['kind']?.toString() ?? 'openai',
      host: json['host']?.toString() ?? '127.0.0.1',
      port: (json['port'] as num?)?.toInt() ?? 8002,
      apiKey: json['apiKey']?.toString() ?? '',
      baseUrl: json['baseUrl']?.toString() ?? '',
      upstreamPath: json['upstreamPath']?.toString() ?? '',
      keys: strList(json['keys']),
      extraModels: strList(json['extraModels']),
    );
    cfg.headers = (json['headers'] is Map)
        ? (json['headers'] as Map)
            .map((k, v) => MapEntry(k.toString(), v.toString()))
        : <String, String>{};
    cfg.opencodeAuthPath = json['opencodeAuthPath']?.toString() ?? '';
    if (json['opencodeProviders'] is List) {
      cfg.opencodeProviders = strList(json['opencodeProviders']);
    }
    if (json['opencodeAccounts'] is Map) {
      cfg.opencodeAccounts = (json['opencodeAccounts'] as Map).map(
        (k, v) => MapEntry(k.toString(), strList(v)),
      );
    }
    if (json['opencodeDisabled'] is List) {
      cfg.opencodeDisabled = strList(json['opencodeDisabled']);
    }
    cfg.maxAttempts = (json['maxAttempts'] as num?)?.toInt() ?? 10;
    cfg.retryIntervalSeconds =
        (json['retryIntervalSeconds'] as num?)?.toInt() ?? 1;
    cfg.switchKeyOnRetry = json['switchKeyOnRetry'] as bool? ?? true;
    cfg.maxConcurrentRequests =
        (json['maxConcurrentRequests'] as num?)?.toInt() ?? 64;
    cfg.maxInFlightPerKey = (json['maxInFlightPerKey'] as num?)?.toInt() ?? 1;
    cfg.streamIdleSeconds = (json['streamIdleSeconds'] as num?)?.toInt() ?? 120;
    cfg.nonStreamIdleSeconds =
        (json['nonStreamIdleSeconds'] as num?)?.toInt() ?? 180;
    cfg.autoRefreshModels = json['autoRefreshModels'] as bool? ?? true;
    cfg.refreshIntervalSeconds =
        (json['refreshIntervalSeconds'] as num?)?.toInt() ?? 300;
    if (json['virtualModels'] is Map) {
      cfg.virtualModels = (json['virtualModels'] as Map)
          .map((k, v) => MapEntry(k.toString(), v.toString()));
    }
    cfg.switchAlias = json['switchAlias']?.toString() ?? 'switch';
    if (json['switchOptionsByAlias'] is Map) {
      cfg.switchOptionsByAlias = (json['switchOptionsByAlias'] as Map)
          .map((k, v) => MapEntry(k.toString(), strList(v)));
    }
    if (json['switchActiveByAlias'] is Map) {
      cfg.switchActiveByAlias = (json['switchActiveByAlias'] as Map)
          .map((k, v) => MapEntry(k.toString(), (v as num?)?.toInt() ?? 0));
    }
    cfg.createdAt = json['createdAt']?.toString() ?? '';
    return cfg;
  }

  static Future<GatewayConfig?> load(String path, {String? id}) async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return GatewayConfig.fromJson(json, id: id);
    } catch (_) {
      return null;
    }
  }

  Future<void> save(String path) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(toJson()),
    );
  }
}
