import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/gateway/registry.dart';
import '../../services/cc_controller.dart';
import '../../services/gateway_controller.dart';
import '../../services/hub_controller.dart';
import '../../services/nim_controller.dart';
import '../theme.dart';
import '../widgets.dart';
import '../cc/pages/keys_page.dart' as cc_keys;
import '../cc/pages/logs_page.dart' as cc_logs;
import '../cc/pages/models_page.dart' as cc_models;
import '../cc/pages/service_page.dart' as cc_service;
import '../gateway/pages/keys_page.dart' as gw_keys;
import '../gateway/pages/logs_page.dart' as gw_logs;
import '../gateway/pages/models_page.dart' as gw_models;
import '../gateway/pages/service_page.dart' as gw_service;
import '../nim/pages/keys_page.dart' as nim_keys;
import '../nim/pages/logs_page.dart' as nim_logs;
import '../nim/pages/models_page.dart' as nim_models;
import '../nim/pages/service_page.dart' as nim_service;
import 'provider_dialog.dart';

/// 与 macOS Runner 通信：同步是否有服务在跑、拦截关窗。
const _windowChannel = MethodChannel('server_hub/window');

class HubHomePage extends StatefulWidget {
  const HubHomePage({super.key, required this.controller});

  final HubController controller;

  @override
  State<HubHomePage> createState() => _HubHomePageState();
}

class _HubHomePageState extends State<HubHomePage> {
  final Map<String, int> _subTab = {};
  bool? _reportedRunning;
  bool _closeDialogVisible = false;

  static const _subTabs = [
    ('服务', Icons.dns_outlined),
    ('密钥', Icons.vpn_key_outlined),
    ('模型', Icons.view_list_outlined),
    ('日志', Icons.article_outlined),
  ];

  @override
  void initState() {
    super.initState();
    _windowChannel.setMethodCallHandler(_handleWindowCall);
    widget.controller.addListener(_syncRunning);
    _syncRunning();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncRunning);
    _windowChannel.setMethodCallHandler(null);
    super.dispose();
  }

  void _syncRunning() {
    final running = widget.controller.anyRunning;
    if (running == _reportedRunning) return;
    _reportedRunning = running;
    _windowChannel
        .invokeMethod<void>('setServiceRunning', running)
        .catchError((_) {});
  }

  Future<void> _handleWindowCall(MethodCall call) async {
    if (call.method != 'closeRequested' || _closeDialogVisible) return;
    if (!widget.controller.anyRunning) {
      await _windowChannel.invokeMethod<void>('closeWindow');
      return;
    }
    _closeDialogVisible = true;
    try {
      final leave = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('还有服务在运行'),
          content: const Text(
            '关闭窗口会停止所有本地代理服务，正在使用这些地址的客户端会立即断开。\n\n确定要停止全部服务并退出吗？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: AppTheme.danger,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('停止全部并退出'),
            ),
          ],
        ),
      );
      if (leave != true) return;
      await widget.controller.stopAll();
      await _windowChannel.invokeMethod<void>('closeWindow');
    } finally {
      _closeDialogVisible = false;
    }
  }

  Color _accentOf(ProviderEntry entry) => switch (entry.kind) {
        'nim' => const Color(0xFF76B900),
        'commandcode' => const Color(0xFF4E8CFF),
        'opencode' => const Color(0xFFE6E6E6),
        _ => const Color(0xFF2EC4B6),
      };

  IconData _iconOf(ProviderEntry entry) => switch (entry.kind) {
        'nim' => Icons.memory,
        'commandcode' => Icons.bolt,
        'opencode' => Icons.terminal,
        _ => Icons.extension_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final hub = widget.controller;
    return Scaffold(
      body: AnimatedBuilder(
        animation: hub,
        builder: (context, _) {
          final entry = hub.selected;
          final index = _subTab[entry?.id] ?? 0;
          return Column(
            children: [
              _TopBar(controller: hub),
              const Divider(height: 1, color: AppTheme.border),
              _ProviderStrip(
                controller: hub,
                accentOf: _accentOf,
                iconOf: _iconOf,
                onAdd: _openAddDialog,
                onMenu: _openProviderMenu,
              ),
              const Divider(height: 1, color: AppTheme.border),
              _SubNav(
                tabs: _subTabs,
                current: index,
                onChanged: (i) {
                  if (entry == null) return;
                  setState(() => _subTab[entry.id] = i);
                },
                trailing: entry == null
                    ? null
                    : _ProviderPower(
                        controller: hub,
                        entry: entry,
                        accent: _accentOf(entry),
                      ),
              ),
              const Divider(height: 1, color: AppTheme.border),
              Expanded(
                child: entry == null
                    ? const EmptyState('没有 provider', icon: Icons.extension_off)
                    : _buildBody(entry, index),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildBody(ProviderEntry entry, int index) {
    final engine = widget.controller.engines[entry.id];
    if (engine is NimController) {
      return switch (index) {
        0 => nim_service.NimServicePage(controller: engine),
        1 => nim_keys.NimKeysPage(controller: engine),
        2 => nim_models.NimModelsPage(controller: engine),
        _ => nim_logs.NimLogsPage(controller: engine),
      };
    }
    if (engine is CcController) {
      return switch (index) {
        0 => cc_service.CcServicePage(controller: engine),
        1 => cc_keys.CcKeysPage(controller: engine),
        2 => cc_models.CcModelsPage(controller: engine),
        _ => cc_logs.CcLogsPage(controller: engine),
      };
    }
    if (engine is GatewayController) {
      return switch (index) {
        0 => gw_service.GatewayServicePage(controller: engine),
        1 => gw_keys.GatewayKeysPage(controller: engine),
        2 => gw_models.GatewayModelsPage(controller: engine),
        _ => gw_logs.GatewayLogsPage(controller: engine),
      };
    }
    final reason = widget.controller.initErrors[entry.id];
    return EmptyState(
      reason == null ? '${entry.name} 初始化失败' : '${entry.name} 初始化失败：$reason',
      icon: Icons.error_outline,
    );
  }

  Future<void> _openAddDialog() async {
    final created = await showDialog<bool>(
      context: context,
      builder: (_) => ProviderDialog(controller: widget.controller),
    );
    if (created == true && mounted) {
      setState(() {});
    }
  }

  Future<void> _openProviderMenu(ProviderEntry entry) async {
    if (entry.isBuiltin) return;
    final action = await showMenu<String>(
      context: context,
      position: const RelativeRect.fromLTRB(0, 0, 0, 0),
      items: const [
        PopupMenuItem(value: 'rename', child: Text('重命名')),
        PopupMenuItem(value: 'edit', child: Text('编辑上游')),
        PopupMenuItem(value: 'delete', child: Text('删除')),
      ],
    );
    if (!mounted || action == null) return;
    final engine = widget.controller.engines[entry.id];
    switch (action) {
      case 'rename':
        final name = await _askText(
          title: '重命名 provider',
          initial: entry.name,
        );
        if (name != null && name.trim().isNotEmpty) {
          await widget.controller.renameProvider(entry.id, name.trim());
        }
      case 'edit':
        if (engine is GatewayController) {
          await showDialog<void>(
            context: context,
            builder: (_) => ProviderEditDialog(controller: engine),
          );
        }
      case 'delete':
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('删除 ${entry.name}？'),
            content: const Text('会停止该代理并删除它的配置与 Key（模型缓存一并清理）。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.danger,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('删除'),
              ),
            ],
          ),
        );
        if (ok == true) {
          await widget.controller.removeProvider(entry.id);
        }
    }
  }

  Future<String?> _askText({required String title, required String initial}) {
    final ctrl = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: '名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.controller});

  final HubController controller;

  @override
  Widget build(BuildContext context) {
    final running = controller.runningCount;
    final total = controller.providers.length;
    return Container(
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: AppTheme.s20),
      color: const Color(0xFF12151B),
      child: Row(
        children: [
          const _HubMark(size: 36),
          const SizedBox(width: AppTheme.s12),
          const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'server_hub',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              Text(
                '本地聚合代理 · 固定地址 + 固定 Key · 顶部切换',
                style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
              ),
            ],
          ),
          const Spacer(),
          Pill(
            '$running / $total 运行中',
            color: running > 0 ? AppTheme.ok : AppTheme.textSecondary,
          ),
          const SizedBox(width: AppTheme.s12),
          OutlinedButton.icon(
            onPressed: controller.startAll,
            icon: const Icon(Icons.play_arrow, size: 16),
            label: const Text('全部启动'),
          ),
          const SizedBox(width: AppTheme.s8),
          OutlinedButton.icon(
            onPressed: controller.stopAll,
            icon: const Icon(Icons.stop, size: 16),
            label: const Text('全部停止'),
          ),
        ],
      ),
    );
  }
}

class _ProviderStrip extends StatelessWidget {
  const _ProviderStrip({
    required this.controller,
    required this.accentOf,
    required this.iconOf,
    required this.onAdd,
    required this.onMenu,
  });

  final HubController controller;
  final Color Function(ProviderEntry) accentOf;
  final IconData Function(ProviderEntry) iconOf;
  final VoidCallback onAdd;
  final ValueChanged<ProviderEntry> onMenu;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 52,
      color: const Color(0xFF101318),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: AppTheme.s12),
              child: Row(
                children: [
                  for (var i = 0; i < controller.providers.length; i++) ...[
                    _ProviderTab(
                      entry: controller.providers[i],
                      selected: i == controller.selectedIndex,
                      running: controller.isRunning(controller.providers[i]),
                      address: controller.addressOf(controller.providers[i]),
                      accent: accentOf(controller.providers[i]),
                      icon: iconOf(controller.providers[i]),
                      onTap: () => controller.select(i),
                      onMenu: () => onMenu(controller.providers[i]),
                    ),
                    const SizedBox(width: 6),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: AppTheme.s8),
          Tooltip(
            message: '新增自定义 OpenAI provider',
            child: Material(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(AppTheme.r10),
              child: InkWell(
                borderRadius: BorderRadius.circular(AppTheme.r10),
                onTap: onAdd,
                child: Container(
                  width: 40,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppTheme.r10),
                    border: Border.all(color: AppTheme.border),
                  ),
                  child: const Icon(Icons.add, size: 18, color: AppTheme.accent),
                ),
              ),
            ),
          ),
          const SizedBox(width: AppTheme.s16),
        ],
      ),
    );
  }
}

class _ProviderTab extends StatelessWidget {
  const _ProviderTab({
    required this.entry,
    required this.selected,
    required this.running,
    required this.address,
    required this.accent,
    required this.icon,
    required this.onTap,
    required this.onMenu,
  });

  final ProviderEntry entry;
  final bool selected;
  final bool running;
  final String address;
  final Color accent;
  final IconData icon;
  final VoidCallback onTap;
  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: address.isEmpty ? entry.name : '$address\n${running ? '运行中' : '已停止'}',
      child: Material(
        color: selected ? accent.withValues(alpha: 0.14) : Colors.transparent,
        borderRadius: BorderRadius.circular(AppTheme.r10),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.r10),
          onTap: onTap,
          onLongPress: entry.isBuiltin ? null : onMenu,
          child: Container(
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: AppTheme.s12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppTheme.r10),
              border: Border.all(
                color: selected ? accent.withValues(alpha: 0.55) : AppTheme.border,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 15, color: selected ? accent : AppTheme.textSecondary),
                const SizedBox(width: AppTheme.s8),
                Text(
                  entry.name,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? AppTheme.textPrimary : AppTheme.textSecondary,
                  ),
                ),
                const SizedBox(width: AppTheme.s8),
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: running ? AppTheme.ok : AppTheme.textMuted,
                    shape: BoxShape.circle,
                  ),
                ),
                if (!entry.isBuiltin) ...[
                  const SizedBox(width: 2),
                  InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: onMenu,
                    child: const Padding(
                      padding: EdgeInsets.all(2),
                      child: Icon(
                        Icons.more_vert,
                        size: 14,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SubNav extends StatelessWidget {
  const _SubNav({
    required this.tabs,
    required this.current,
    required this.onChanged,
    this.trailing,
  });

  final List<(String, IconData)> tabs;
  final int current;
  final ValueChanged<int> onChanged;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 44,
      color: AppTheme.bg,
      padding: const EdgeInsets.symmetric(horizontal: AppTheme.s12),
      child: Row(
        children: [
          for (var i = 0; i < tabs.length; i++) ...[
            _SubNavItem(
              label: tabs[i].$1,
              icon: tabs[i].$2,
              selected: i == current,
              onTap: () => onChanged(i),
            ),
            if (i != tabs.length - 1) const SizedBox(width: 4),
          ],
          if (trailing != null) ...[
            const Spacer(),
            trailing!,
          ],
        ],
      ),
    );
  }
}

/// 当前 provider 的单独启停：地址 + 启停按钮，四个子页签下都可见，
/// 不用切到「服务」页也能开停（nim / cc 原本只有全部启动）。
class _ProviderPower extends StatelessWidget {
  const _ProviderPower({
    required this.controller,
    required this.entry,
    required this.accent,
  });

  final HubController controller;
  final ProviderEntry entry;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final running = controller.isRunning(entry);
    final toggling = controller.isToggling(entry.id);
    final address = controller.addressOf(entry);
    final color = running ? AppTheme.danger : AppTheme.ok;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (address.isNotEmpty)
          Text(
            address,
            style: const TextStyle(
              fontSize: 11,
              fontFamily: 'Menlo',
              color: AppTheme.textMuted,
            ),
          ),
        const SizedBox(width: AppTheme.s10),
        Tooltip(
          message: running
              ? '只停掉 ${entry.name}（其它 provider 不受影响）'
              : '只启动 ${entry.name}',
          child: SizedBox(
            height: 28,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                foregroundColor: color,
                side: BorderSide(color: color.withValues(alpha: 0.5)),
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              onPressed: toggling ? null : () => _toggle(context, running),
              icon: toggling
                  ? SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.6,
                        valueColor: AlwaysStoppedAnimation(color),
                      ),
                    )
                  : Icon(
                      running ? Icons.stop : Icons.play_arrow,
                      size: 14,
                    ),
              label: Text(running ? '停止' : '启动'),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _toggle(BuildContext context, bool running) async {
    final error = await controller.toggleService(entry);
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    if (error != null) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(error),
          backgroundColor: AppTheme.danger,
          duration: const Duration(seconds: 4),
        ),
      );
      return;
    }
    if (!running) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('${entry.name} 已启动 · ${controller.addressOf(entry)}'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }
}

class _SubNavItem extends StatelessWidget {
  const _SubNavItem({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppTheme.accent : AppTheme.textSecondary;
    return Material(
      color: selected ? AppTheme.accentSoft : Colors.transparent,
      borderRadius: BorderRadius.circular(AppTheme.r10),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.r10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  color: color,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}


/// 品牌标记：一条总线 + 四个节点（绿 / 蓝 / 银 / 青），与应用图标同一套图形。
class _HubMark extends StatelessWidget {
  const _HubMark({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF151A22), Color(0xFF0E1218)],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
        borderRadius: BorderRadius.circular(size * 0.26),
        border: Border.all(color: const Color(0xFF2C3444)),
      ),
      child: CustomPaint(painter: _HubMarkPainter()),
    );
  }
}

class _HubMarkPainter extends CustomPainter {
  const _HubMarkPainter();

  static const _nodeColors = [
    Color(0xFF76B900),
    Color(0xFF4E8CFF),
    Color(0xFFE9EDF5),
    Color(0xFF2EC4B6),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final barY = h * 0.63;
    final barH = h * 0.078;
    final barLeft = w * 0.12;
    final barRight = w * 0.88;

    final bar = Paint()..color = const Color(0xFFE9EDF5);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(barLeft, barY, barRight, barY + barH),
        Radius.circular(barH),
      ),
      bar,
    );

    final dotR = w * 0.078;
    final stemW = w * 0.052;
    final dotY = h * 0.41;
    for (var i = 0; i < _nodeColors.length; i++) {
      final x = barLeft + (barRight - barLeft) * (i + 0.5) / _nodeColors.length;
      final stem = Paint()..color = const Color(0xFFD7DDE9);
      canvas.drawRect(
        Rect.fromLTRB(x - stemW / 2, dotY, x + stemW / 2, barY + barH * 0.5),
        stem,
      );
      canvas.drawCircle(
        Offset(x, dotY),
        dotR,
        Paint()..color = _nodeColors[i],
      );
    }
  }

  @override
  bool shouldRepaint(covariant _HubMarkPainter oldDelegate) => false;
}
