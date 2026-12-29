import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../services/gateway_controller.dart';
import '../../../core/gateway/hub_paths.dart';
import '../../theme.dart';
import '../../widgets.dart';

/// 服务页（opencode_server / 自定义 provider 共用）：
/// 接入地址 / 固定 Key / 运行统计 / 重试与并发 / 上游设置。
class GatewayServicePage extends StatefulWidget {
  const GatewayServicePage({super.key, required this.controller});

  final GatewayController controller;

  @override
  State<GatewayServicePage> createState() => _GatewayServicePageState();
}

class _GatewayServicePageState extends State<GatewayServicePage> {
  late final TextEditingController _host;
  late final TextEditingController _port;
  late final TextEditingController _apiKey;
  late final TextEditingController _baseUrl;
  late final TextEditingController _models;
  late final TextEditingController _headers;
  late final TextEditingController _maxAttempts;
  late final TextEditingController _retryInterval;
  late final TextEditingController _concurrency;
  late final TextEditingController _perKey;
  late final TextEditingController _streamIdle;
  late final TextEditingController _nonStreamIdle;
  late final TextEditingController _refreshInterval;
  bool _advanced = false;
  bool _revealKey = false;

  @override
  void initState() {
    super.initState();
    final c = widget.controller.config;
    _host = TextEditingController(text: c.host);
    _port = TextEditingController(text: '${c.port}');
    _apiKey = TextEditingController(text: c.apiKey);
    _baseUrl = TextEditingController(text: c.baseUrl);
    _models = TextEditingController(text: c.extraModels.join('\n'));
    _headers = TextEditingController(
      text: c.headers.entries.map((e) => '${e.key}: ${e.value}').join('\n'),
    );
    _maxAttempts = TextEditingController(text: '${c.maxAttempts}');
    _retryInterval = TextEditingController(text: '${c.retryIntervalSeconds}');
    _concurrency = TextEditingController(text: '${c.maxConcurrentRequests}');
    _perKey = TextEditingController(text: '${c.maxInFlightPerKey}');
    _streamIdle = TextEditingController(text: '${c.streamIdleSeconds}');
    _nonStreamIdle = TextEditingController(text: '${c.nonStreamIdleSeconds}');
    _refreshInterval = TextEditingController(text: '${c.refreshIntervalSeconds}');
  }

  @override
  void dispose() {
    for (final c in [
      _host,
      _port,
      _apiKey,
      _baseUrl,
      _models,
      _headers,
      _maxAttempts,
      _retryInterval,
      _concurrency,
      _perKey,
      _streamIdle,
      _nonStreamIdle,
      _refreshInterval,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  int? _intOf(TextEditingController c) => int.tryParse(c.text.trim());

  Map<String, String> _parseHeaders(String text) {
    final out = <String, String>{};
    for (final line in text.split('\n')) {
      final t = line.trim();
      if (t.isEmpty || !t.contains(':')) continue;
      final i = t.indexOf(':');
      final k = t.substring(0, i).trim();
      final v = t.substring(i + 1).trim();
      if (k.isNotEmpty) out[k] = v;
    }
    return out;
  }

  Future<void> _save() async {
    await widget.controller.updateConfig(
      host: _host.text.trim().isEmpty ? null : _host.text.trim(),
      port: _intOf(_port),
      apiKey: _apiKey.text.trim().isEmpty ? null : _apiKey.text.trim(),
      baseUrl: _baseUrl.text,
      extraModels: _models.text
          .split('\n')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      headers: _parseHeaders(_headers.text),
      maxAttempts: _intOf(_maxAttempts),
      retryIntervalSeconds: _intOf(_retryInterval),
      maxConcurrentRequests: _intOf(_concurrency),
      maxInFlightPerKey: _intOf(_perKey),
      streamIdleSeconds: _intOf(_streamIdle),
      nonStreamIdleSeconds: _intOf(_nonStreamIdle),
      refreshIntervalSeconds: _intOf(_refreshInterval),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已保存（端口改动需重启服务生效）')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final stats = c.serverStats;
        final req = (stats?['requests'] as Map?)?.cast<String, dynamic>() ?? {};
        final running = c.serviceRunning;
        return ListView(
          padding: const EdgeInsets.all(AppTheme.s20),
          children: [
            SectionCard(
              title: '运行状态',
              subtitle: c.config.isOpencode
                  ? 'opencode_server · 按 provider 适配构造上游请求'
                  : '自定义 OpenAI 兼容 provider',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor:
                          running ? AppTheme.danger : AppTheme.accent,
                      foregroundColor: running ? Colors.white : Colors.black,
                    ),
                    icon: Icon(running ? Icons.stop : Icons.play_arrow, size: 18),
                    label: Text(running ? '停止服务' : '启动服务'),
                    onPressed: () async {
                      if (running) {
                        await c.stopService();
                      } else {
                        await c.startService();
                      }
                    },
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Pill(
                        running ? '运行中' : '已停止',
                        color: running ? AppTheme.ok : AppTheme.textSecondary,
                      ),
                      const SizedBox(width: AppTheme.s8),
                      Pill('${c.keysCount} Key'),
                      const SizedBox(width: AppTheme.s8),
                      Expanded(
                        child: Text(
                          c.address,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontFamily: AppTheme.mono,
                            fontSize: 12,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '复制地址',
                        icon: const Icon(Icons.copy, size: 16),
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: c.address));
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: AppTheme.s12),
                  Wrap(
                    spacing: AppTheme.s12,
                    runSpacing: AppTheme.s12,
                    children: [
                      StatTile(
                        label: '总请求',
                        value: '${req['total'] ?? 0}',
                        icon: Icons.swap_vert,
                      ),
                      StatTile(
                        label: '成功',
                        value: '${req['success'] ?? 0}',
                        color: AppTheme.accent,
                        icon: Icons.check_circle_outline,
                      ),
                      StatTile(
                        label: '失败',
                        value: '${req['failed'] ?? 0}',
                        color: AppTheme.danger,
                        icon: Icons.error_outline,
                      ),
                      StatTile(
                        label: '并发中',
                        value: '${req['active'] ?? 0}',
                        color: AppTheme.warn,
                        icon: Icons.bolt,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppTheme.s16),
            SectionCard(
              title: '接入参数',
              subtitle: '客户端填这套固定地址 + 固定 Key',
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _Field(
                          label: '监听地址',
                          controller: _host,
                        ),
                      ),
                      const SizedBox(width: AppTheme.s12),
                      Expanded(
                        child: _Field(label: '端口', controller: _port),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppTheme.s12),
                  Row(
                    children: [
                      Expanded(
                        child: _Field(
                          label: '固定 Key（客户端用）',
                          controller: _apiKey,
                          obscure: !_revealKey,
                          suffix: IconButton(
                            icon: Icon(
                              _revealKey
                                  ? Icons.visibility_off
                                  : Icons.visibility,
                              size: 16,
                            ),
                            onPressed: () =>
                                setState(() => _revealKey = !_revealKey),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppTheme.s12),
                      Expanded(
                        child: _Field(
                          label: '模型缓存刷新秒数',
                          controller: _refreshInterval,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (!c.config.isOpencode) ...[
              const SizedBox(height: AppTheme.s16),
              SectionCard(
                title: '上游',
                subtitle: 'OpenAI 兼容 Base URL + Key 池；请求按 OpenAI 协议重新构造后发出',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _Field(
                      label: 'Base URL（如 https://api.example.com/v1）',
                      controller: _baseUrl,
                    ),
                    const SizedBox(height: AppTheme.s12),
                    _Field(
                      label: '手工登记的模型（可选，每行一个；上游不支持 /models 时用）',
                      controller: _models,
                      maxLines: 3,
                    ),
                    const SizedBox(height: AppTheme.s12),
                    _Field(
                      label: '附加 Header（可选，每行 key: value）',
                      controller: _headers,
                      maxLines: 2,
                    ),
                  ],
                ),
              ),
            ] else ...[
              const SizedBox(height: AppTheme.s16),
              SectionCard(
                title: 'opencode 登录态',
                subtitle: '读取 opencode 自己的 auth.json；模型目录优先用 hub 抓的最新一份',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextButton.icon(
                      onPressed: c.catalogLoading
                          ? null
                          : () => c.refreshModelCatalog(),
                      icon: const Icon(Icons.cloud_download, size: 16),
                      label: const Text('刷新模型目录'),
                    ),
                    TextButton.icon(
                      onPressed: () async {
                        await c.reloadAccounts();
                        await c.refreshModels(force: true);
                      },
                      icon: const Icon(Icons.refresh, size: 16),
                      label: const Text('重新读取'),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    MonoValue(
                      c.config.opencodeAuthPath.isEmpty
                          ? HubPaths.opencodeAuthFile
                          : c.config.opencodeAuthPath,
                    ),
                    const SizedBox(height: AppTheme.s8),
                    Wrap(
                      spacing: AppTheme.s8,
                      runSpacing: AppTheme.s8,
                      children: [
                        for (final p in c.config.opencodeProviders)
                          Pill(
                            p,
                            color: c.pool.keys.any((k) => k.provider == p)
                                ? AppTheme.ok
                                : AppTheme.textMuted,
                          ),
                      ],
                    ),
                    const SizedBox(height: AppTheme.s8),
                    const Text(
                      'github-copilot：GitHub OAuth → Copilot token 交换后带 Copilot 专用 header；\n'
                      'google：Gemini 的 OpenAI 兼容端点；opencode：zen 网关。',
                      style: TextStyle(
                        fontSize: 11,
                        color: AppTheme.textMuted,
                        height: 1.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: AppTheme.s16),
            SectionCard(
              title: '重试与并发',
              subtitle: '429 换 Key、5xx/超时换 Key，请求级 4xx 直接失败',
              trailing: TextButton.icon(
                onPressed: () => setState(() => _advanced = !_advanced),
                icon: Icon(
                  _advanced ? Icons.expand_less : Icons.expand_more,
                  size: 16,
                ),
                label: Text(_advanced ? '收起' : '展开'),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _Field(label: '最大尝试次数', controller: _maxAttempts),
                      ),
                      const SizedBox(width: AppTheme.s12),
                      Expanded(
                        child: _Field(label: '重试间隔（秒）', controller: _retryInterval),
                      ),
                      const SizedBox(width: AppTheme.s12),
                      Expanded(
                        child: _Field(label: '并发上限', controller: _concurrency),
                      ),
                      const SizedBox(width: AppTheme.s12),
                      Expanded(
                        child: _Field(label: '单 Key 并发', controller: _perKey),
                      ),
                    ],
                  ),
                  if (_advanced) ...[
                    const SizedBox(height: AppTheme.s12),
                    Row(
                      children: [
                        Expanded(
                          child: _Field(
                            label: '流式静默超时（秒）',
                            controller: _streamIdle,
                          ),
                        ),
                        const SizedBox(width: AppTheme.s12),
                        Expanded(
                          child: _Field(
                            label: '非流式超时（秒）',
                            controller: _nonStreamIdle,
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: AppTheme.s12),
                  Row(
                    children: [
                      FilledButton.icon(
                        onPressed: _save,
                        icon: const Icon(Icons.save_outlined, size: 16),
                        label: const Text('保存配置'),
                      ),
                      const SizedBox(width: AppTheme.s12),
                      TextButton.icon(
                        onPressed: c.resetRateLimits,
                        icon: const Icon(Icons.restart_alt, size: 16),
                        label: const Text('重置限流记录'),
                      ),
                      const SizedBox(width: AppTheme.s12),
                      TextButton.icon(
                        onPressed: () => HubPaths.openDir(HubPaths.providerDir(c.id)),
                        icon: const Icon(Icons.folder_open, size: 16),
                        label: const Text('打开数据目录'),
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

class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    required this.controller,
    this.obscure = false,
    this.suffix,
    this.maxLines = 1,
  });

  final String label;
  final TextEditingController controller;
  final bool obscure;
  final Widget? suffix;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
        ),
        const SizedBox(height: AppTheme.s4),
        TextField(
          controller: controller,
          obscureText: obscure,
          maxLines: maxLines,
          style: const TextStyle(fontFamily: AppTheme.mono, fontSize: 12),
          decoration: InputDecoration(
            isDense: true,
            suffixIcon: suffix,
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
