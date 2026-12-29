import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../core/gateway/config.dart';
import '../core/gateway/engine.dart';
import '../core/gateway/hub_paths.dart';
import '../core/gateway/key_pool.dart';
import '../core/gateway/log.dart';
import '../core/gateway/models.dart';
import '../core/gateway/opencode_route.dart';
import '../core/gateway/plain_route.dart';
import '../core/gateway/route.dart';

/// opencode_server 与每个自定义 provider 的控制器：
/// 配置 / Key 池 / 模型 / 日志 / 启停，界面按 provider 各持一份。
class GatewayController extends ChangeNotifier {
  GatewayController({required this.configPath});

  final String configPath;

  late GatewayConfig config;
  late GatewayLog log;
  final GatewayKeyPool pool = GatewayKeyPool();
  late GatewayRoute route;
  late GatewayEngine engine;

  GatewayModelSnapshot? snapshot;
  bool modelsLoading = false;
  bool catalogLoading = false;
  String? modelsError;
  DateTime? modelsRefreshedAt;
  bool _initialized = false;

  Timer? _uiTimer;
  Timer? _refreshTimer;

  String get id => config.id;
  String get name => config.name;
  String get kind => config.kind;
  bool get serviceRunning => engine.isRunning;
  String get address =>
      'http://${config.host}:${config.port}/v1';
  int get keysCount => pool.length;
  bool get initialized => _initialized;

  List<GatewayModel> get models => snapshot?.models ?? const [];

  bool get _modelsFresh {
    final t = modelsRefreshedAt;
    if (t == null) return false;
    return DateTime.now().difference(t).inSeconds <
        config.refreshIntervalSeconds;
  }

  Future<void> init() async {
    config = await GatewayConfig.load(configPath, id: _idFromPath()) ??
        GatewayConfig(
          id: _idFromPath(),
          name: _idFromPath(),
          kind: 'openai',
          port: 8003,
          apiKey: 'sk-hub-${DateTime.now().millisecondsSinceEpoch}',
          createdAt: DateTime.now().toIso8601String(),
        );
    await HubPaths.ensureProviderDir(config.id);
    _ensureApiKey();
    log = GatewayLog(filePath: HubPaths.providerLog(config.id));
    await log.resetForRestart();

    if (config.isOpencode) {
      route = OpenCodeRoute(
        log: (level, message) => _routeLog(level, message),
        authPath: config.opencodeAuthPath.isEmpty
            ? HubPaths.opencodeAuthFile
            : config.opencodeAuthPath,
        catalogPath: HubPaths.modelsDevCatalog,
      );
      await (route as OpenCodeRoute).reload(
        modelsCachePath: HubPaths.opencodeModelsCache,
        configPath: HubPaths.opencodeConfigFile,
      );
      await _loadOpencodeAccounts();
    } else {
      route = PlainOpenAiRoute(log: (level, message) => _routeLog(level, message));
      _loadCustomKeys();
    }

    engine = GatewayEngine(
      config: config,
      pool: pool,
      log: log,
      route: route,
      modelsProvider: () async {
        if (snapshot == null) return null;
        return snapshot;
      },
      onUsage: () => notifyListeners(),
    );

    await _loadModelCache();
    _initialized = true;

    log.info(
      '${config.name} 初始化完成：${config.isOpencode ? 'opencode 协议适配' : 'OpenAI 兼容上游'} '
      '· ${pool.length} 个账号',
    );

    _uiTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      notifyListeners();
    });
    _scheduleRefresh();
    unawaited(refreshModels(force: false));
    unawaited(_refreshCatalogIfStale());
    notifyListeners();
  }

  void _routeLog(String level, String message) {
    switch (level) {
      case 'warn':
        log.warn(message);
      case 'error':
        log.error(message);
      default:
        log.info(message);
    }
  }

  String _idFromPath() {
    final parts = configPath.split('/');
    return parts.length >= 2 ? parts[parts.length - 2] : 'provider';
  }

  void _ensureApiKey() {
    if (config.apiKey.isEmpty) {
      final rand = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
      config.apiKey = 'sk-hub-$rand';
    }
  }

  void _loadCustomKeys() {
    final entries = <GatewayKey>[];
    for (final k in config.keys) {
      final key = k.trim();
      if (key.isEmpty) continue;
      entries.add(GatewayKey(key, source: 'config'));
    }
    pool.replaceAll(entries);
  }

  /// opencode：登录态账号 + 界面补充的账号（provider 亲和）。
  /// 登录态里被用户在 hub 里删掉的账号（记在 opencodeDisabled）这里跳过，
  /// 所以删掉不会再回来；auth.json 本身只读、不改。
  Future<void> _loadOpencodeAccounts() async {
    final entries = <GatewayKey>[];
    final disabled = config.opencodeDisabled.map(_normDisabled).toSet();
    final auth = (route as OpenCodeRoute).accounts;
    for (final entry in auth.entries) {
      for (final acc in entry.value) {
        if (disabled.contains(_disableId(entry.key, acc.secret))) continue;
        entries.add(
          GatewayKey(
            acc.secret,
            provider: entry.key,
            source: 'opencode',
            label: acc.type,
          ),
        );
      }
    }
    final rebuilt = <String, List<String>>{};
    var moved = 0;
    for (final entry in config.opencodeAccounts.entries) {
      for (final raw in entry.value) {
        final key = raw.trim();
        if (key.isEmpty) continue;
        // 归属写错就永远挑不到账号：能从前缀认出来就按认出来的算，并顺手把配置改正。
        final detected = detectOpencodeProvider(key);
        final provider = detected ?? entry.key;
        if (detected != null && detected != entry.key) {
          moved++;
          log.warn(
            '「${entry.key}」下的 ${_maskSecret(key)} 看着是 $provider 的 Key，'
            '已按 $provider 归属使用',
          );
        }
        rebuilt.putIfAbsent(provider, () => <String>[]).add(key);
        entries.add(
          GatewayKey(key, provider: provider, source: 'config'),
        );
      }
    }
    if (moved > 0) {
      config.opencodeAccounts
        ..clear()
        ..addAll(rebuilt);
      await config.save(configPath);
    }
    pool.replaceAll(entries);
  }

  static String _maskSecret(String k) =>
      k.length <= 10 ? k : '${k.substring(0, 6)}…${k.substring(k.length - 4)}';

  /// 移除记录统一成 `provider:hash`（小写、去空格），兼容手改过的旧值。
  static String _normDisabled(String raw) =>
      raw.trim().toLowerCase().replaceAll(' ', '');

  static String _disableId(String provider, String secret) {
    final hash = sha256.convert(utf8.encode(secret)).toString().substring(0, 16);
    return '${provider.toLowerCase()}:$hash';
  }

  /// 把被删掉的 opencode 登录态账号全部恢复（清空 disabled 表）。
  Future<void> restoreOpencodeAccounts() async {
    if (!config.isOpencode) return;
    if (config.opencodeDisabled.isEmpty) {
      log.info('没有需要恢复的账号');
      return;
    }
    final n = config.opencodeDisabled.length;
    config.opencodeDisabled.clear();
    await config.save(configPath);
    await reloadAccounts();
    log.success('已恢复 $n 个 opencode 账号');
  }

  /// 拉一份最新的 models.dev 目录（opencode 自己的缓存可能几个月没更新）。
  Future<void> refreshModelCatalog() async {
    if (!config.isOpencode) return;
    catalogLoading = true;
    notifyListeners();
    try {
      final n = await (route as OpenCodeRoute).refreshCatalog();
      if (n > 0) {
        await (route as OpenCodeRoute).reload(
          modelsCachePath: HubPaths.opencodeModelsCache,
          configPath: HubPaths.opencodeConfigFile,
        );
      }
    } finally {
      catalogLoading = false;
      notifyListeners();
    }
    await refreshModels(force: true);
  }

  /// 启动时目录太旧就后台偷偷更新一次（超过一天 / 或者根本没有）。
  /// 关掉「自动刷新模型」时不联网，避免用户以为它只在手动点的时候才走网络。
  Future<void> _refreshCatalogIfStale() async {
    if (!config.isOpencode || !config.autoRefreshModels) return;
    var stale = true;
    try {
      final file = File(HubPaths.modelsDevCatalog);
      if (await file.exists()) {
        final age = DateTime.now().difference(await file.lastModified());
        stale = age > const Duration(hours: 24);
      }
    } catch (_) {}
    if (!stale) return;
    await refreshModelCatalog();
  }

  Future<void> reloadAccounts() async {
    if (config.isOpencode) {
      await (route as OpenCodeRoute).reload(
        modelsCachePath: HubPaths.opencodeModelsCache,
        configPath: HubPaths.opencodeConfigFile,
      );
      await _loadOpencodeAccounts();
      log.success('已重新读取 opencode 登录态（${pool.length} 个账号）');
    } else {
      _loadCustomKeys();
      log.success('已重新加载 Key 池（${pool.length} 个）');
    }
    notifyListeners();
  }

  // ── 模型 ─────────────────────────────────────────

  Future<void> _loadModelCache() async {
    try {
      final file = File(HubPaths.providerModelsCache(config.id));
      if (!await file.exists()) return;
      final json = jsonDecode(await file.readAsString());
      if (json is Map<String, dynamic>) {
        snapshot = GatewayModelSnapshot.fromJson(json);
        modelsRefreshedAt = snapshot!.refreshedAt;
      }
    } catch (_) {}
  }

  Future<void> _saveModelCache() async {
    final s = snapshot;
    if (s == null) return;
    try {
      final file = File(HubPaths.providerModelsCache(config.id));
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(s.toJson()));
    } catch (_) {}
  }

  Future<void> refreshModels({bool force = false}) async {
    if (modelsLoading) return;
    if (!force && _modelsFresh) return;
    modelsLoading = true;
    notifyListeners();
    try {
      final s = await route.loadModels(config: config, pool: pool);
      snapshot = s;
      modelsError = s.error;
      modelsRefreshedAt = DateTime.now();
      for (final note in s.notes) {
        log.info('模型目录：$note');
      }
      if (s.error != null) {
        log.warn('模型刷新：${s.error}');
      } else {
        log.success('模型清单已刷新：${s.models.length} 个');
      }
      await _saveModelCache();
    } catch (e) {
      modelsError = '$e';
      log.error('模型刷新失败: $e');
    } finally {
      modelsLoading = false;
      notifyListeners();
    }
  }

  void _scheduleRefresh() {
    _refreshTimer?.cancel();
    if (!config.autoRefreshModels) return;
    _refreshTimer = Timer.periodic(
      Duration(seconds: config.refreshIntervalSeconds),
      (_) => refreshModels(force: false),
    );
  }

  // ── Key ──────────────────────────────────────────

  /// 追加 Key。opencode 需要 provider 前缀（`provider:key` 或只填 key 追加到默认 provider）。
  Future<({int added, int skipped, List<String> corrected})> addKeysFromText(
    String text, {
    String? provider,
  }) async {
    var added = 0;
    var skipped = 0;
    final corrected = <String>[];
    final lines = text.split(RegExp(r'[\n,]'));
    for (final line in lines) {
      var raw = line.trim();
      if (raw.isEmpty || raw.startsWith('#')) continue;
      var targetProvider = provider;
      // provider=key / provider:key 两种写法都接受
      final m = RegExp(r'^([a-z0-9-]+)\s*[:=]\s*(.+)$').firstMatch(raw);
      if (m != null && _looksLikeProvider(m.group(1)!)) {
        targetProvider = m.group(1);
        raw = m.group(2)!.trim();
      }
      if (raw.isEmpty) {
        skipped++;
        continue;
      }
      if (config.isOpencode) {
        // 前缀比下拉框更可信：oc_sk_ → opencode(zen)、gho_/ghu_ → copilot、AIza → google。
        // 归属写错的话模型永远挑不到这个 Key。
        final detected = detectOpencodeProvider(raw);
        if (detected != null &&
            targetProvider != null &&
            detected != targetProvider) {
          corrected.add('${_maskSecret(raw)} → $detected');
          log.warn('Key ${_maskSecret(raw)} 是 $detected 的，已按 $detected 归属');
        }
        final p = detected ??
            targetProvider ??
            (config.opencodeProviders.isEmpty
                ? 'github-copilot'
                : config.opencodeProviders.first);
        final list = config.opencodeAccounts.putIfAbsent(p, () => <String>[]);
        if (list.contains(raw)) {
          skipped++;
          continue;
        }
        list.add(raw);
        added++;
      } else {
        if (config.keys.contains(raw)) {
          skipped++;
          continue;
        }
        config.keys.add(raw);
        added++;
      }
    }
    if (added > 0) {
      await config.save(configPath);
      await reloadAccounts();
    }
    return (added: added, skipped: skipped, corrected: corrected);
  }

  bool _looksLikeProvider(String p) {
    const known = {
      'github-copilot',
      'google',
      'opencode',
      'anthropic',
      'openai',
      'openrouter',
    };
    return known.contains(p) ||
        config.opencodeProviders.contains(p) ||
        (route is OpenCodeRoute && (route as OpenCodeRoute).accounts.containsKey(p));
  }

  Future<void> removeKey(GatewayKey key) async {
    if (config.isOpencode) {
      final provider = key.provider;
      if (provider != null) {
        // 登录态带来的账号：auth.json 只读，记到 disabled 表里才删得掉。
        if (key.source == 'opencode') {
          final id = _disableId(provider, key.key);
          if (!config.opencodeDisabled.any((e) => _normDisabled(e) == id)) {
            config.opencodeDisabled.add(id);
          }
        } else {
          final list = config.opencodeAccounts[provider];
          if (list != null) {
            list.remove(key.key);
            if (list.isEmpty) config.opencodeAccounts.remove(provider);
          }
        }
      }
    } else {
      config.keys.remove(key.key);
    }
    await config.save(configPath);
    await reloadAccounts();
  }

  Future<void> clearKeys() async {
    if (config.isOpencode) {
      // 登录态账号也一起“清空”，否则按钮点了像没反应（下同 removeKey）。
      for (final key in pool.keys) {
        final provider = key.provider;
        if (provider == null || key.source != 'opencode') continue;
        final id = _disableId(provider, key.key);
        if (!config.opencodeDisabled.any((e) => _normDisabled(e) == id)) {
          config.opencodeDisabled.add(id);
        }
      }
      config.opencodeAccounts.clear();
    } else {
      config.keys.clear();
    }
    await config.save(configPath);
    await reloadAccounts();
  }

  void resetRateLimits() {
    final n = pool.resetRateLimits();
    log.info('已重置 $n 个账号的限流记录');
    notifyListeners();
  }

  // ── 启停 ─────────────────────────────────────────

  Future<void> startService() async {
    if (serviceRunning) return;
    if (pool.length == 0) {
      log.error('无法启动：Key / 账号池为空');
      return;
    }
    if (!config.isOpencode && config.baseUrl.trim().isEmpty) {
      log.error('无法启动：未配置上游 Base URL');
      return;
    }
    try {
      await engine.start();
      log.info('客户端接入地址：$address  固定 Key：${config.apiKey}');
      _scheduleRefresh();
      notifyListeners();
    } catch (e) {
      log.error('启动失败（端口 ${config.port} 可能被占用）: $e');
      notifyListeners();
    }
  }

  Future<void> stopService() async {
    if (!serviceRunning) return;
    await engine.stop();
    _refreshTimer?.cancel();
    notifyListeners();
  }

  // ── 配置 ─────────────────────────────────────────

  Future<void> updateConfig({
    String? name,
    String? host,
    int? port,
    String? apiKey,
    String? baseUrl,
    String? upstreamPath,
    List<String>? extraModels,
    int? maxAttempts,
    int? retryIntervalSeconds,
    bool? switchKeyOnRetry,
    int? maxConcurrentRequests,
    int? maxInFlightPerKey,
    int? streamIdleSeconds,
    int? nonStreamIdleSeconds,
    bool? autoRefreshModels,
    int? refreshIntervalSeconds,
    Map<String, String>? headers,
  }) async {
    if (name != null && name.trim().isNotEmpty) config.name = name.trim();
    if (host != null) config.host = host;
    if (port != null) config.port = port;
    if (apiKey != null && apiKey.trim().isNotEmpty) config.apiKey = apiKey.trim();
    if (baseUrl != null) config.baseUrl = baseUrl.trim();
    if (upstreamPath != null) config.upstreamPath = upstreamPath;
    if (extraModels != null) config.extraModels = extraModels;
    if (maxAttempts != null) config.maxAttempts = maxAttempts;
    if (retryIntervalSeconds != null) {
      config.retryIntervalSeconds = retryIntervalSeconds;
    }
    if (switchKeyOnRetry != null) config.switchKeyOnRetry = switchKeyOnRetry;
    if (maxConcurrentRequests != null) {
      config.maxConcurrentRequests = maxConcurrentRequests;
    }
    if (maxInFlightPerKey != null) config.maxInFlightPerKey = maxInFlightPerKey;
    if (streamIdleSeconds != null) config.streamIdleSeconds = streamIdleSeconds;
    if (nonStreamIdleSeconds != null) {
      config.nonStreamIdleSeconds = nonStreamIdleSeconds;
    }
    if (autoRefreshModels != null) config.autoRefreshModels = autoRefreshModels;
    if (refreshIntervalSeconds != null) {
      config.refreshIntervalSeconds = refreshIntervalSeconds;
    }
    if (headers != null) config.headers = headers;
    await config.save(configPath);
    notifyListeners();
  }

  // ── 虚拟模型 ──────────────────────────────────────

  Future<void> setVirtualModel(String alias, String target) async {
    alias = alias.trim();
    if (alias.isEmpty || target.isEmpty) return;
    config.virtualModels[alias] = target;
    final i = config.optionsOf(alias).indexOf(target);
    if (i >= 0) config.switchActiveByAlias[alias] = i;
    await config.save(configPath);
    log.info('虚拟模型 $alias → $target');
    notifyListeners();
  }

  Future<void> removeVirtualModel(String alias) async {
    config.virtualModels.remove(alias);
    config.switchOptionsByAlias.remove(alias);
    config.switchActiveByAlias.remove(alias);
    await config.save(configPath);
    notifyListeners();
  }

  Future<void> flipSwitch([String? alias]) async {
    final a = alias ?? config.switchAlias;
    config.flipSwitch(a);
    await config.save(configPath);
    log.info('Switch 模型 $a → ${config.virtualModels[a]}');
    notifyListeners();
  }

  Future<void> setSwitchOptions(
    String alias,
    List<String> options,
    int activeIndex,
  ) async {
    if (options.isEmpty) return;
    config.switchOptionsByAlias[alias] = List<String>.from(options);
    final idx = activeIndex.clamp(0, options.length - 1);
    config.switchActiveByAlias[alias] = idx;
    config.virtualModels[alias] = options[idx];
    await config.save(configPath);
    notifyListeners();
  }

  Map<String, dynamic>? get serverStats => engine.isRunning ? engine.stats() : null;

  @override
  void dispose() {
    _uiTimer?.cancel();
    _refreshTimer?.cancel();
    engine.stop();
    super.dispose();
  }
}
