import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/gateway/hub_paths.dart';
import '../../../core/gateway/log.dart';
import '../../../services/gateway_controller.dart';
import '../../theme.dart';
import '../../widgets.dart';

/// 日志页：实时日志 + 级别过滤 + 导出。
class GatewayLogsPage extends StatefulWidget {
  const GatewayLogsPage({super.key, required this.controller});

  final GatewayController controller;

  @override
  State<GatewayLogsPage> createState() => _GatewayLogsPageState();
}

class _GatewayLogsPageState extends State<GatewayLogsPage> {
  final _scroll = ScrollController();
  StreamSubscription<GatewayLogEntry>? _sub;
  GatewayLogLevel? _level;
  bool _autoScroll = true;

  @override
  void initState() {
    super.initState();
    _sub = widget.controller.log.stream.listen((_) {
      if (!mounted) return;
      setState(() {});
      if (_autoScroll) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scroll.hasClients) {
            _scroll.jumpTo(_scroll.position.maxScrollExtent);
          }
        });
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _openFile() async {
    await widget.controller.log.flush();
    await HubPaths.openDir(HubPaths.providerDir(widget.controller.id));
  }

  @override
  Widget build(BuildContext context) {
    final log = widget.controller.log;
    final entries = _level == null
        ? log.entries
        : log.entries.where((e) => e.level == _level).toList();
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppTheme.s20,
            vertical: AppTheme.s10,
          ),
          child: Row(
            children: [
              const Text(
                '实时日志',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: AppTheme.s12),
              for (final level in [
                null,
                GatewayLogLevel.info,
                GatewayLogLevel.success,
                GatewayLogLevel.warn,
                GatewayLogLevel.error,
              ])
                Padding(
                  padding: const EdgeInsets.only(right: AppTheme.s8),
                  child: _LevelChip(
                    label: level == null ? '全部' : _labelOf(level),
                    color: level == null ? AppTheme.textSecondary : _colorOf(level),
                    selected: _level == level,
                    onTap: () => setState(() => _level = level),
                  ),
                ),
              const Spacer(),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    '自动滚动',
                    style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                  ),
                  Switch(
                    value: _autoScroll,
                    onChanged: (v) => setState(() => _autoScroll = v),
                  ),
                ],
              ),
              TextButton.icon(
                onPressed: () {
                  final text = log.entries
                      .map((e) => '${e.timeText} [${e.levelText}] ${e.message}')
                      .join('\n');
                  Clipboard.setData(ClipboardData(text: text));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('已复制当前日志')),
                  );
                },
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('复制'),
              ),
              TextButton.icon(
                onPressed: _openFile,
                icon: const Icon(Icons.folder_open, size: 16),
                label: const Text('日志目录'),
              ),
            ],
          ),
        ),
        const Divider(height: 1, color: AppTheme.border),
        Expanded(
          child: entries.isEmpty
              ? const EmptyState('暂无日志', icon: Icons.article_outlined)
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppTheme.s20,
                    vertical: AppTheme.s8,
                  ),
                  itemCount: entries.length,
                  itemBuilder: (context, i) {
                    final e = entries[i];
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            e.timeText,
                            style: const TextStyle(
                              fontFamily: AppTheme.mono,
                              fontSize: 11,
                              color: AppTheme.textMuted,
                            ),
                          ),
                          const SizedBox(width: AppTheme.s8),
                          SizedBox(
                            width: 52,
                            child: Text(
                              e.levelText,
                              style: TextStyle(
                                fontFamily: AppTheme.mono,
                                fontSize: 11,
                                color: _colorOf(e.level),
                              ),
                            ),
                          ),
                          Expanded(
                            child: SelectableText(
                              e.message,
                              style: const TextStyle(
                                fontFamily: AppTheme.mono,
                                fontSize: 11.5,
                                color: AppTheme.textPrimary,
                                height: 1.45,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  String _labelOf(GatewayLogLevel level) => switch (level) {
        GatewayLogLevel.info => 'INFO',
        GatewayLogLevel.success => 'OK',
        GatewayLogLevel.warn => 'WARN',
        GatewayLogLevel.error => 'ERROR',
      };

  Color _colorOf(GatewayLogLevel level) => switch (level) {
        GatewayLogLevel.info => AppTheme.textSecondary,
        GatewayLogLevel.success => AppTheme.ok,
        GatewayLogLevel.warn => AppTheme.warn,
        GatewayLogLevel.error => AppTheme.danger,
      };
}

class _LevelChip extends StatelessWidget {
  const _LevelChip({
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.16) : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? color.withValues(alpha: 0.5) : AppTheme.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: selected ? color : AppTheme.textSecondary,
          ),
        ),
      ),
    );
  }
}
