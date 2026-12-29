import 'package:flutter/material.dart';

import '../../../core/gateway/key_pool.dart';
import '../../../services/gateway_controller.dart';
import '../../theme.dart';
import '../../widgets.dart';

/// 密钥页：Key 池（opencode 为按 provider 归属的账号池）。
class GatewayKeysPage extends StatefulWidget {
  const GatewayKeysPage({super.key, required this.controller});

  final GatewayController controller;

  @override
  State<GatewayKeysPage> createState() => _GatewayKeysPageState();
}

class _GatewayKeysPageState extends State<GatewayKeysPage> {
  final _text = TextEditingController();
  String? _hint;
  String? _provider;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    final result = await widget.controller.addKeysFromText(
      text,
      provider: _provider,
    );
    setState(() {
      _hint = '已添加 ${result.added} 个，跳过 ${result.skipped} 个'
          '${result.corrected.isEmpty ? '' : '；按前缀改了归属：${result.corrected.join('、')}'}';
    });
    _text.clear();
    await widget.controller.refreshModels(force: true);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final isOpencode = c.config.isOpencode;
        final providers = c.config.opencodeProviders;
        return ListView(
          padding: const EdgeInsets.all(AppTheme.s20),
          children: [
            SectionCard(
              title: isOpencode ? '补充账号 / Key' : '录入 Key',
              subtitle: isOpencode
                  ? '列出来的就是 opencode 登录态里的账号（来自 auth.json，只读）；'
                      '在这里可以移除不用的账号，或补充同 provider 的额外 Key'
                  : '每行一个 Key（也可用逗号分隔），# 开头为注释',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isOpencode && c.config.opencodeDisabled.isNotEmpty)
                    TextButton.icon(
                      onPressed: () async {
                        await c.restoreOpencodeAccounts();
                        await c.refreshModels(force: true);
                      },
                      icon: const Icon(Icons.undo, size: 16),
                      label: Text('恢复账号 (${c.config.opencodeDisabled.length})'),
                    ),
                  TextButton.icon(
                    onPressed: () async {
                      await c.clearKeys();
                      await c.refreshModels(force: true);
                    },
                    icon: const Icon(Icons.delete_outline, size: 16),
                    label: const Text('清空'),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (isOpencode) ...[
                    Row(
                      children: [
                        const Text(
                          '归属 provider',
                          style: TextStyle(
                            fontSize: 11,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(width: AppTheme.s8),
                        DropdownButton<String>(
                          value: _provider ?? providers.firstOrNull,
                          underline: const SizedBox.shrink(),
                          dropdownColor: AppTheme.surfaceHigh,
                          items: [
                            for (final p in providers)
                              DropdownMenuItem(value: p, child: Text(p)),
                          ],
                          onChanged: (v) => setState(() => _provider = v),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppTheme.s8),
                  ],
                  TextField(
                    controller: _text,
                    minLines: 4,
                    maxLines: 8,
                    style: const TextStyle(
                      fontFamily: AppTheme.mono,
                      fontSize: 12,
                    ),
                    decoration: InputDecoration(
                      hintText: isOpencode
                          ? 'ghu_xxx（GitHub OAuth token） / AIza...（Google API Key） / zen key'
                          : 'sk-xxx\nyk-xxx',
                      hintStyle: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textMuted,
                      ),
                      filled: true,
                      fillColor: AppTheme.surfaceAlt,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(AppTheme.r10),
                        borderSide: const BorderSide(color: AppTheme.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(AppTheme.r10),
                        borderSide: const BorderSide(color: AppTheme.border),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppTheme.s12),
                  Row(
                    children: [
                      FilledButton.icon(
                        onPressed: _add,
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加到 Key 池'),
                      ),
                      const SizedBox(width: AppTheme.s12),
                      TextButton.icon(
                        onPressed: c.reloadAccounts,
                        icon: const Icon(Icons.refresh, size: 16),
                        label: const Text('重新加载账号'),
                      ),
                      const SizedBox(width: AppTheme.s12),
                      TextButton.icon(
                        onPressed: c.resetRateLimits,
                        icon: const Icon(Icons.restart_alt, size: 16),
                        label: const Text('重置限流'),
                      ),
                      if (_hint != null) ...[
                        const SizedBox(width: AppTheme.s12),
                        Text(
                          _hint!,
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (isOpencode) ...[
                    const SizedBox(height: AppTheme.s8),
                    const Text(
                      '提示：也可以写成 provider:key（如 github-copilot:ghu_xxx）。'
                      'GitHub Copilot 需要 ghu_ 开头的 OAuth token，Google 用 API Key。\n'
                      '移除登录态里的账号只记在 hub 自己的配置里（不写 auth.json），'
                      '想找回来点上面的「恢复账号」。',
                      style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: AppTheme.s16),
            SectionCard(
              title: 'Key 池',
              subtitle: '共 ${c.pool.length} 个 · 可用 ${c.pool.keys.where((k) => !k.cooling).length} 个',
              child: c.pool.keys.isEmpty
                  ? const EmptyState(
                      'Key 池为空 — 先录入 Key，或（opencode）先在 opencode 里登录',
                      icon: Icons.key_off_outlined,
                    )
                  : Column(
                      children: [
                        for (final key in c.pool.keys)
                          _KeyTile(
                            entry: key,
                            onRemove: () => c.removeKey(key),
                          ),
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _KeyTile extends StatelessWidget {
  const _KeyTile({required this.entry, required this.onRemove});

  final GatewayKey entry;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final cooling = entry.cooling;
    final color = cooling ? AppTheme.warn : AppTheme.ok;
    return Container(
      margin: const EdgeInsets.only(bottom: AppTheme.s8),
      padding: const EdgeInsets.symmetric(
        horizontal: AppTheme.s12,
        vertical: AppTheme.s10,
      ),
      decoration: BoxDecoration(
        color: AppTheme.surfaceAlt,
        borderRadius: BorderRadius.circular(AppTheme.r10),
        border: Border.all(color: AppTheme.border),
      ),
      child: Row(
        children: [
          StatusDot(color: color, label: entry.statusText),
          const SizedBox(width: AppTheme.s12),
          if (entry.provider != null) ...[
            Pill(entry.provider!, color: AppTheme.accent),
            const SizedBox(width: AppTheme.s8),
          ],
          if (entry.source == 'opencode') ...[
            const Pill('登录态', color: AppTheme.textSecondary),
            const SizedBox(width: AppTheme.s8),
          ],
          Expanded(
            child: Text(
              entry.masked,
              style: const TextStyle(
                fontFamily: AppTheme.mono,
                fontSize: 12,
                color: AppTheme.textPrimary,
              ),
            ),
          ),
          Text(
            '成功 ${entry.success} · 失败 ${entry.failures} · 429 ${entry.rate429}',
            style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
          ),
          const SizedBox(width: AppTheme.s8),
          IconButton(
            tooltip: '移除',
            icon: const Icon(Icons.close, size: 14),
            color: AppTheme.textSecondary,
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }
}
