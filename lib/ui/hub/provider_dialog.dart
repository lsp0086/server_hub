import 'package:flutter/material.dart';

import '../../core/gateway/hub_paths.dart';
import '../../services/gateway_controller.dart';
import '../../services/hub_controller.dart';
import '../theme.dart';
import '../widgets.dart';


/// 「+」新增一个自定义 OpenAI 兼容 provider。
class ProviderDialog extends StatefulWidget {
  const ProviderDialog({super.key, required this.controller});

  final HubController controller;

  @override
  State<ProviderDialog> createState() => _ProviderDialogState();
}

class _ProviderDialogState extends State<ProviderDialog> {
  late final TextEditingController _name;
  late final TextEditingController _baseUrl;
  late final TextEditingController _port;
  late final TextEditingController _apiKey;
  String? _error;

  @override
  void initState() {
    super.initState();
    final ports = widget.controller.ports;
    var next = 8003;
    while (ports.contains(next)) {
      next++;
    }
    final count = widget.controller.providers
        .where((p) => !p.isBuiltin)
        .length;
    _name = TextEditingController(text: 'custom-${count + 1}');
    _baseUrl = TextEditingController();
    _port = TextEditingController(text: '$next');
    _apiKey = TextEditingController();
  }

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    _port.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final port = int.tryParse(_port.text.trim());
    if (port == null || port < 1 || port > 65535) {
      setState(() => _error = '端口不合法');
      return;
    }
    if (widget.controller.ports.contains(port)) {
      setState(() => _error = '端口 $port 已被其他 provider 占用');
      return;
    }
    if (_baseUrl.text.trim().isEmpty) {
      setState(() => _error = '请填写上游 Base URL（例如 https://api.example.com/v1）');
      return;
    }
    final created = await widget.controller.addCustomProvider(
      name: _name.text,
      baseUrl: _baseUrl.text,
      apiKey: _apiKey.text,
      port: port,
    );
    if (!mounted) return;
    if (created == null) {
      setState(() => _error = widget.controller.lastError ?? '创建失败');
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新增自定义 Provider'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '新增后会在顶部多一个标签，独立端口、独立 Key 池与模型清单，'
              '客户端填它的地址 + 固定 Key 即可用。',
              style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
            ),
            const SizedBox(height: AppTheme.s16),
            _field('名称', _name, hint: '显示在顶部标签上'),
            const SizedBox(height: AppTheme.s12),
            _field(
              '上游 Base URL',
              _baseUrl,
              hint: 'https://api.example.com/v1（OpenAI 兼容）',
            ),
            const SizedBox(height: AppTheme.s12),
            Row(
              children: [
                Expanded(child: _field('端口', _port)),
                const SizedBox(width: AppTheme.s12),
                Expanded(
                  child: _field('固定 Key（留空自动生成）', _apiKey),
                ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: AppTheme.s12),
              Text(
                _error!,
                style: const TextStyle(fontSize: 12, color: AppTheme.danger),
              ),
            ],
            const SizedBox(height: AppTheme.s12),
            const Text(
              '创建后到「密钥」页录入 Key，到「模型」页拉取模型清单。',
              style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: widget.controller.busy ? null : _submit,
          child: Text(widget.controller.busy ? '创建中…' : '创建'),
        ),
      ],
    );
  }

  Widget _field(String label, TextEditingController c, {String? hint}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
        ),
        const SizedBox(height: AppTheme.s4),
        TextField(
          controller: c,
          style: const TextStyle(fontFamily: AppTheme.mono, fontSize: 12),
          decoration: InputDecoration(
            isDense: true,
            hintText: hint,
            hintStyle: const TextStyle(
              fontSize: 11,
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
      ],
    );
  }
}

/// 编辑已有自定义 provider 的上游配置。
class ProviderEditDialog extends StatefulWidget {
  const ProviderEditDialog({super.key, required this.controller});

  final GatewayController controller;

  @override
  State<ProviderEditDialog> createState() => _ProviderEditDialogState();
}

class _ProviderEditDialogState extends State<ProviderEditDialog> {
  late final TextEditingController _name;
  late final TextEditingController _baseUrl;
  late final TextEditingController _port;
  late final TextEditingController _apiKey;
  late final TextEditingController _models;

  @override
  void initState() {
    super.initState();
    final c = widget.controller.config;
    _name = TextEditingController(text: c.name);
    _baseUrl = TextEditingController(text: c.baseUrl);
    _port = TextEditingController(text: '${c.port}');
    _apiKey = TextEditingController(text: c.apiKey);
    _models = TextEditingController(text: c.extraModels.join('\n'));
  }

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    _port.dispose();
    _apiKey.dispose();
    _models.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await widget.controller.updateConfig(
      name: _name.text,
      baseUrl: _baseUrl.text,
      port: int.tryParse(_port.text.trim()),
      apiKey: _apiKey.text,
      extraModels: _models.text
          .split('\n')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
    );
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑上游'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _row('名称', _name),
            const SizedBox(height: AppTheme.s12),
            _row('Base URL', _baseUrl),
            const SizedBox(height: AppTheme.s12),
            Row(
              children: [
                Expanded(child: _row('端口', _port)),
                const SizedBox(width: AppTheme.s12),
                Expanded(child: _row('固定 Key', _apiKey)),
              ],
            ),
            const SizedBox(height: AppTheme.s12),
            _row('手工模型（每行一个，可选）', _models, maxLines: 3),
            const SizedBox(height: AppTheme.s8),
            MonoValue(HubPaths.providerConfig(widget.controller.id)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }

  Widget _row(String label, TextEditingController c, {int maxLines = 1}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
        ),
        const SizedBox(height: AppTheme.s4),
        TextField(
          controller: c,
          maxLines: maxLines,
          style: const TextStyle(fontFamily: AppTheme.mono, fontSize: 12),
          decoration: InputDecoration(
            isDense: true,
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
      ],
    );
  }
}
