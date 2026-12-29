import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/gateway/config.dart';
import '../core/gateway/hub_paths.dart';
import '../core/gateway/registry.dart';
import 'cc_controller.dart';
import 'gateway_controller.dart';
import 'nim_controller.dart';

/// Hub 中枢：持有固定 provider（nim / commandcode / opencode）与用户用「+」
/// 新增的自定义 provider，负责注册表、选中项与统一启停。
class HubController extends ChangeNotifier {
  late HubRegistry registry;

  /// provider id → 引擎控制器（NimController / CcController / GatewayController）
  final Map<String, ChangeNotifier> engines = {};

  /// provider id → 初始化异常（界面直接展示原因，避免只看到“失败”两个字）。
  final Map<String, String> initErrors = {};

  int _selected = 0;
  bool _busy = false;
  String? _error;

  int get selectedIndex => _selected;
  bool get busy => _busy;
  String? get lastError => _error;

  List<ProviderEntry> get providers => registry.providers;

  ProviderEntry? get selected =>
      _selected >= 0 && _selected < providers.length ? providers[_selected] : null;

  void select(int index) {
    if (index < 0 || index >= providers.length) return;
    _selected = index;
    notifyListeners();
  }

  Future<void> init() async {
    registry = await HubRegistry.load();
    for (final entry in registry.providers) {
      await _createEngine(entry);
    }
    notifyListeners();
  }

  Future<void> _createEngine(ProviderEntry entry) async {
    try {
      switch (entry.kind) {
        case 'nim':
          final c = NimController();
          await c.init();
          engines[entry.id] = c;
          relay(c);
        case 'commandcode':
          final c = CcController();
          await c.init();
          engines[entry.id] = c;
          relay(c);
        case 'opencode':
        case 'openai':
        default:
          if (entry.kind == 'opencode') {
            await _ensureOpencodeConfig(entry);
          }
          final c = GatewayController(
            configPath: HubPaths.providerConfig(entry.id),
          );
          await c.init();
          if (c.name != entry.name && entry.kind != 'opencode') {
            entry.name = c.name;
          }
          engines[entry.id] = c;
          relay(c);
      }
    } catch (e, st) {
      _error = '${entry.name} 初始化失败：$e';
      initErrors[entry.id] = '$e';
      debugPrint('${entry.name} 初始化失败: $e\n$st');
    }
  }

  /// opencode 是固定内置项，首次运行没有配置文件时先落一份 kind=opencode 的默认配置。
  /// 否则 GatewayController 会走到自定义 OpenAI 兜底（端口 8003、空 Base URL、0 账号），
  /// 界面上就成了一个点不起来的 opencode 标签。
  Future<void> _ensureOpencodeConfig(ProviderEntry entry) async {
    await HubPaths.ensureProviderDir(entry.id);
    final path = HubPaths.providerConfig(entry.id);
    if (await File(path).exists()) return;
    final cfg = GatewayConfig(
      id: entry.id,
      name: entry.name,
      kind: 'opencode',
      port: 8002,
      apiKey: 'sk-hub-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}',
      createdAt: DateTime.now().toIso8601String(),
    );
    await cfg.save(path);
  }

  T? engineOf<T>(String id) {
    final e = engines[id];
    if (e is T) return e as T;
    return null;
  }

  /// 各 provider 的监听都汇总到 hub，顶部状态与标签徽标才会同步刷新。
  void relay(ChangeNotifier notifier) {
    notifier.addListener(notifyListeners);
  }

  ProviderEntry? _entryOf(String id) {
    for (final p in providers) {
      if (p.id == id) return p;
    }
    return null;
  }

  bool isRunning(ProviderEntry entry) {
    final e = engines[entry.id];
    if (e is NimController) return e.serviceRunning;
    if (e is CcController) return e.serviceRunning;
    if (e is GatewayController) return e.serviceRunning;
    return false;
  }

  String addressOf(ProviderEntry entry) {
    final e = engines[entry.id];
    if (e is NimController) return e.address;
    if (e is CcController) return e.address;
    if (e is GatewayController) return e.address;
    return '';
  }

  int keysOf(ProviderEntry entry) {
    final e = engines[entry.id];
    if (e is NimController) return e.keysCount;
    if (e is CcController) return e.keysCount;
    if (e is GatewayController) return e.keysCount;
    return 0;
  }

  int get runningCount =>
      providers.where(isRunning).length;

  bool get anyRunning => runningCount > 0;

  int portOf(ProviderEntry entry) => switch (engines[entry.id]) {
        final NimController c => c.config.port,
        final CcController c => c.config.port,
        final GatewayController c => c.config.port,
        _ => 0,
      };

  Set<int> get ports => {
        for (final entry in providers)
          ...switch (engines[entry.id]) {
            final NimController c => {c.config.port},
            final CcController c => {c.config.port},
            final GatewayController c => {c.config.port},
            _ => <int>{},
          },
      };

  // ── 自定义 provider ────────────────────────────────

  Future<GatewayController?> addCustomProvider({
    required String name,
    required String baseUrl,
    required String apiKey,
    int? port,
  }) async {
    _busy = true;
    notifyListeners();
    try {
      final id = registry.nextCustomId();
      final assigned = port ?? registry.nextCustomPort(ports);
      final cfg = GatewayConfig(
        id: id,
        name: name.trim().isEmpty ? '自定义 Provider' : name.trim(),
        kind: 'openai',
        port: assigned,
        apiKey: apiKey.trim().isEmpty
            ? 'sk-hub-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
            : apiKey.trim(),
        baseUrl: baseUrl.trim(),
        createdAt: DateTime.now().toIso8601String(),
      );
      await HubPaths.ensureProviderDir(id);
      await cfg.save(HubPaths.providerConfig(id));

      final entry = ProviderEntry(id: id, kind: 'openai', name: cfg.name);
      registry.providers.add(entry);
      await registry.save();

      final c = GatewayController(configPath: HubPaths.providerConfig(id));
      await c.init();
      engines[id] = c;
      relay(c);
      _selected = registry.providers.length - 1;
      notifyListeners();
      return c;
    } catch (e) {
      _error = '新增 provider 失败：$e';
      return null;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> removeProvider(String id) async {
    final entry = _entryOf(id);
    if (entry == null || entry.isBuiltin) return;
    final engine = engines.remove(id);
    if (engine is GatewayController) {
      await engine.stopService();
      engine.dispose();
    }
    registry.providers.removeWhere((p) => p.id == id);
    await registry.save();
    if (_selected >= providers.length) _selected = providers.length - 1;
    notifyListeners();
  }

  Future<void> renameProvider(String id, String name) async {
    final entry = _entryOf(id);
    if (entry == null) return;
    entry.name = name.trim().isEmpty ? entry.name : name.trim();
    final engine = engines[id];
    if (engine is GatewayController) {
      await engine.updateConfig(name: entry.name);
    }
    await registry.save();
    notifyListeners();
  }

  // ── 单个 provider 启停 ────────────────────────────

  /// 正在启停中的 provider id：按钮转圈并挡住重复点击。
  final Set<String> _toggling = {};

  bool isToggling(String id) => _toggling.contains(id);

  /// 启动前能一眼说清的原因，避免点了没反应只能去翻日志。
  String? startBlocker(ProviderEntry entry) {
    final e = engines[entry.id];
    if (e == null) return initErrors[entry.id] ?? '引擎未就绪';
    if (keysOf(entry) == 0) return 'Key 池为空，先到「密钥」页添加 Key 或账号';
    if (e is GatewayController &&
        !e.config.isOpencode &&
        e.config.baseUrl.trim().isEmpty) {
      return '还没配上游 Base URL';
    }
    return null;
  }

  Future<String?> toggleService(ProviderEntry entry) =>
      isRunning(entry) ? stopProvider(entry) : startProvider(entry);

  /// 单独启动一个 provider。成功返回 null，失败返回给用户看的原因。
  Future<String?> startProvider(ProviderEntry entry) async {
    if (_toggling.contains(entry.id) || isRunning(entry)) return null;
    final engine = engines[entry.id];
    if (engine == null) return initErrors[entry.id] ?? '${entry.name} 引擎未就绪';
    final blocker = startBlocker(entry);
    if (blocker != null) return '${entry.name}：$blocker';
    _toggling.add(entry.id);
    notifyListeners();
    try {
      await _startEngine(engine);
      if (!isRunning(entry)) {
        return '${entry.name} 没能启动（端口 ${portOf(entry)} 可能被占用），详情见「日志」页';
      }
      return null;
    } catch (e) {
      return '${entry.name} 启动失败：$e';
    } finally {
      _toggling.remove(entry.id);
      notifyListeners();
    }
  }

  /// 单独停掉一个 provider。
  Future<String?> stopProvider(ProviderEntry entry) async {
    if (_toggling.contains(entry.id) || !isRunning(entry)) return null;
    final engine = engines[entry.id];
    if (engine == null) return null;
    _toggling.add(entry.id);
    notifyListeners();
    try {
      await _stopEngine(engine);
      return null;
    } catch (e) {
      return '${entry.name} 停止失败：$e';
    } finally {
      _toggling.remove(entry.id);
      notifyListeners();
    }
  }

  Future<void> _startEngine(ChangeNotifier engine) async {
    if (engine is NimController) {
      await engine.startService();
    } else if (engine is CcController) {
      await engine.startService();
    } else if (engine is GatewayController) {
      await engine.startService();
    }
  }

  Future<void> _stopEngine(ChangeNotifier engine) async {
    if (engine is NimController) {
      await engine.stopService();
    } else if (engine is CcController) {
      await engine.stopService();
    } else if (engine is GatewayController) {
      await engine.stopService();
    }
  }

  // ── 统一启停 ──────────────────────────────────────

  Future<void> startAll() async {
    for (final entry in List.of(providers)) {
      try {
        await startProvider(entry);
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> stopAll() async {
    for (final entry in List.of(providers)) {
      try {
        await stopProvider(entry);
      } catch (_) {}
    }
    notifyListeners();
  }

  @override
  void dispose() {
    for (final e in engines.values) {
      if (e is NimController) e.dispose();
      if (e is CcController) e.dispose();
      if (e is GatewayController) e.dispose();
    }
    super.dispose();
  }
}
