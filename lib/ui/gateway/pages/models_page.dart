import 'package:flutter/material.dart';

import '../../../core/gateway/models.dart';
import '../../../services/gateway_controller.dart';
import '../../theme.dart';
import '../../widgets.dart';

/// 模型页：上游模型清单 + 虚拟模型（别名）与 Switch。
class GatewayModelsPage extends StatefulWidget {
  const GatewayModelsPage({super.key, required this.controller});

  final GatewayController controller;

  @override
  State<GatewayModelsPage> createState() => _GatewayModelsPageState();
}

class _GatewayModelsPageState extends State<GatewayModelsPage> {
  final _search = TextEditingController();
  final _alias = TextEditingController();
  String? _aliasTarget;
  String _filter = '';

  @override
  void dispose() {
    _search.dispose();
    _alias.dispose();
    super.dispose();
  }

  List<GatewayModel> _visible(List<GatewayModel> models) {
    if (_filter.trim().isEmpty) return models;
    final q = _filter.toLowerCase();
    return models
        .where((m) =>
            m.id.toLowerCase().contains(q) ||
            m.name.toLowerCase().contains(q) ||
            m.provider.toLowerCase().contains(q))
        .toList();
  }

  Future<void> _addAlias() async {
    final alias = _alias.text.trim();
    final target = _aliasTarget;
    if (alias.isEmpty || target == null || target.isEmpty) return;
    await widget.controller.setVirtualModel(alias, target);
    _alias.clear();
    setState(() => _aliasTarget = null);
  }

  /// 给某个别名挑多个候选：≥2 个就能在行内一键翻转。
  Future<void> _editCandidates(String alias, List<String> all) async {
    final picked = await showDialog<List<String>>(
      context: context,
      builder: (_) => _CandidateDialog(
        models: all,
        initial: widget.controller.config.optionsOf(alias),
      ),
    );
    if (picked == null || picked.isEmpty) return;
    await widget.controller.setSwitchOptions(alias, picked, 0);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final models = c.models;
        final shown = _visible(models);
        final snapshot = c.snapshot;
        final aliases = c.config.virtualModels;
        return ListView(
          padding: const EdgeInsets.all(AppTheme.s20),
          children: [
            SectionCard(
              title: '模型清单',
              subtitle: snapshot == null
                  ? '尚未拉取'
                  : '${models.length} 个 · 更新于 ${snapshot.refreshedAt.hour.toString().padLeft(2, '0')}:'
                      '${snapshot.refreshedAt.minute.toString().padLeft(2, '0')}',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (c.catalogLoading || c.modelsLoading)
                    const Padding(
                      padding: EdgeInsets.only(right: AppTheme.s8),
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  if (c.config.isOpencode)
                    TextButton.icon(
                      onPressed: c.catalogLoading
                          ? null
                          : () => c.refreshModelCatalog(),
                      icon: const Icon(Icons.cloud_download, size: 16),
                      label: const Text('刷新目录'),
                    ),
                  TextButton.icon(
                    onPressed: () => c.refreshModels(force: true),
                    icon: const Icon(Icons.download, size: 16),
                    label: const Text('拉取模型'),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (c.modelsError != null) ...[
                    Text(
                      c.modelsError!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.warn,
                      ),
                    ),
                    const SizedBox(height: AppTheme.s8),
                  ],
                  TextField(
                    controller: _search,
                    onChanged: (v) => setState(() => _filter = v),
                    style: const TextStyle(fontSize: 12),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: '搜索模型（id / 名称 / provider）',
                      hintStyle: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textMuted,
                      ),
                      prefixIcon: const Icon(Icons.search, size: 16),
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
                  if (shown.isEmpty)
                    const EmptyState('没有模型 — 检查上游 Base URL / Key，或重新拉取')
                  else
                    Wrap(
                      spacing: AppTheme.s8,
                      runSpacing: AppTheme.s8,
                      children: [
                        for (final m in shown.take(200))
                          _ModelChip(model: m),
                      ],
                    ),
                  if (shown.length > 200)
                    Padding(
                      padding: const EdgeInsets.only(top: AppTheme.s8),
                      child: Text(
                        '只显示前 200 个（共 ${shown.length} 个），用搜索缩小范围',
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppTheme.textMuted,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: AppTheme.s16),
            SectionCard(
              title: '虚拟模型 / Switch',
              subtitle: '客户端固定填别名，在这里切换真实模型（多候选时可一键翻转）',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (aliases.isEmpty)
                    const EmptyState('还没有别名 — 在下面新增一个', icon: Icons.label_outline)
                  else
                    Column(
                      children: [
                        for (final entry in aliases.entries)
                          _AliasRow(
                            alias: entry.key,
                            target: entry.value,
                            options: c.config.optionsOf(entry.key),
                            activeIndex: c.config.activeIndexOf(entry.key),
                            models: models.map((m) => m.id).toList(),
                            onFlip: () => c.flipSwitch(entry.key),
                            onRemove: () => c.removeVirtualModel(entry.key),
                            onTarget: (t) => c.setVirtualModel(entry.key, t),
                            onCandidates: () => _editCandidates(
                              entry.key,
                              models.map((m) => m.id).toList(),
                            ),
                          ),
                      ],
                    ),
                  const SizedBox(height: AppTheme.s12),
                  Row(
                    children: [
                      SizedBox(
                        width: 200,
                        child: TextField(
                          controller: _alias,
                          style: const TextStyle(
                            fontFamily: AppTheme.mono,
                            fontSize: 12,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: '别名，如 fast',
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
                      ),
                      const SizedBox(width: AppTheme.s12),
                      SizedBox(
                        width: 320,
                        child: ModelPicker(
                          label: '真实模型',
                          models: models.map((m) => m.id).toList(),
                          value: _aliasTarget,
                          onChanged: (v) => setState(() => _aliasTarget = v),
                        ),
                      ),
                      const SizedBox(width: AppTheme.s12),
                      FilledButton.icon(
                        onPressed: _addAlias,
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('新增别名'),
                      ),
                    ],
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

class _ModelChip extends StatelessWidget {
  const _ModelChip({required this.model});

  final GatewayModel model;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTheme.s10,
        vertical: 6,
      ),
      decoration: BoxDecoration(
        color: AppTheme.surfaceAlt,
        borderRadius: BorderRadius.circular(AppTheme.r10),
        border: Border.all(color: AppTheme.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (model.provider.isNotEmpty) ...[
            Text(
              model.provider,
              style: const TextStyle(
                fontSize: 10,
                color: AppTheme.textMuted,
              ),
            ),
            const SizedBox(width: 6),
          ],
          Text(
            model.provider.isEmpty
                ? model.id
                : model.id.substring(model.provider.length + 1),
            style: const TextStyle(
              fontFamily: AppTheme.mono,
              fontSize: 12,
              color: AppTheme.textPrimary,
            ),
          ),
          if (model.context > 0) ...[
            const SizedBox(width: 6),
            Text(
              '${(model.context / 1000).round()}k',
              style: const TextStyle(fontSize: 10, color: AppTheme.textMuted),
            ),
          ],
          if (model.free) ...[
            const SizedBox(width: 6),
            const Pill('free', color: AppTheme.ok),
          ],
        ],
      ),
    );
  }
}

class _AliasRow extends StatelessWidget {
  const _AliasRow({
    required this.alias,
    required this.target,
    required this.options,
    required this.activeIndex,
    required this.models,
    required this.onFlip,
    required this.onRemove,
    required this.onTarget,
    required this.onCandidates,
  });

  final String alias;
  final String target;
  final List<String> options;
  final int activeIndex;
  final List<String> models;
  final VoidCallback onFlip;
  final VoidCallback onRemove;
  final ValueChanged<String> onTarget;
  final VoidCallback onCandidates;

  @override
  Widget build(BuildContext context) {
    final switchable = options.length >= 2;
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
          SizedBox(
            width: 160,
            child: Text(
              alias,
              style: const TextStyle(
                fontFamily: AppTheme.mono,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: ModelPicker(
              label: '目标',
              models: models,
              value: target,
              onChanged: (v) {
                if (v != null) onTarget(v);
              },
            ),
          ),
          if (switchable) ...[
            const SizedBox(width: AppTheme.s8),
            Pill(
              '${activeIndex + 1}/${options.length}',
              color: AppTheme.accent,
            ),
            TextButton.icon(
              onPressed: onFlip,
              icon: const Icon(Icons.swap_horiz, size: 16),
              label: const Text('切换'),
            ),
          ],
          IconButton(
            tooltip: switchable ? '编辑候选（当前 ${options.length} 个）' : '设为多候选，可一键翻转',
            icon: const Icon(Icons.tune, size: 15),
            color: AppTheme.textSecondary,
            onPressed: onCandidates,
          ),
          IconButton(
            tooltip: '删除别名',
            icon: const Icon(Icons.close, size: 14),
            color: AppTheme.textSecondary,
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }
}

/// 候选模型多选：给一个别名挂多个真实模型，顺序即翻转顺序。
class _CandidateDialog extends StatefulWidget {
  const _CandidateDialog({required this.models, required this.initial});

  final List<String> models;
  final List<String> initial;

  @override
  State<_CandidateDialog> createState() => _CandidateDialogState();
}

class _CandidateDialogState extends State<_CandidateDialog> {
  final _search = TextEditingController();
  late final List<String> _picked = [...widget.initial];
  String _filter = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _filter.trim().toLowerCase();
    final shown = q.isEmpty
        ? widget.models
        : widget.models.where((m) => m.toLowerCase().contains(q)).toList();
    return AlertDialog(
      title: const Text('候选模型'),
      content: SizedBox(
        width: 560,
        height: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _search,
              onChanged: (v) => setState(() => _filter = v),
              style: const TextStyle(fontSize: 12),
              decoration: const InputDecoration(
                isDense: true,
                hintText: '搜索模型',
                prefixIcon: Icon(Icons.search, size: 16),
              ),
            ),
            const SizedBox(height: AppTheme.s8),
            Text(
              _picked.isEmpty
                  ? '一个都没选 — 选 2 个以上就能在别名行一键翻转'
                  : '已选 ${_picked.length} 个：${_picked.map(_short).join(' → ')}',
              style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
            ),
            const SizedBox(height: AppTheme.s8),
            Expanded(
              child: ListView(
                children: [
                  for (final m in shown)
                    CheckboxListTile(
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      contentPadding: EdgeInsets.zero,
                      value: _picked.contains(m),
                      title: Text(
                        m,
                        style: const TextStyle(
                          fontFamily: AppTheme.mono,
                          fontSize: 12,
                        ),
                      ),
                      onChanged: (on) => setState(() {
                        if (on == true) {
                          if (!_picked.contains(m)) _picked.add(m);
                        } else {
                          _picked.remove(m);
                        }
                      }),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _picked.isEmpty
              ? null
              : () => Navigator.of(context).pop(List<String>.from(_picked)),
          child: const Text('保存'),
        ),
      ],
    );
  }

  /// provider/model → model（提示行太长时只留模型名）。
  String _short(String id) {
    final slash = id.indexOf('/');
    return slash > 0 ? id.substring(slash + 1) : id;
  }
}
