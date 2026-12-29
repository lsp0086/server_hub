import 'dart:async';
import 'dart:convert';
import 'dart:io';

enum GatewayLogLevel { info, warn, error, success }

class GatewayLogEntry {
  GatewayLogEntry(this.time, this.level, this.message);

  final DateTime time;
  final GatewayLogLevel level;
  final String message;

  String get timeText =>
      '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}:${time.second.toString().padLeft(2, '0')}';

  String get levelText => switch (level) {
        GatewayLogLevel.info => 'INFO',
        GatewayLogLevel.warn => 'WARN',
        GatewayLogLevel.error => 'ERROR',
        GatewayLogLevel.success => 'OK',
      };
}

/// 内存日志 + 追加写文件（best effort），新引擎（opencode / 自定义）共用。
class GatewayLog {
  GatewayLog({required this.filePath, this.maxEntries = 1000});

  final String filePath;
  final int maxEntries;
  final List<GatewayLogEntry> entries = [];
  final _controller = StreamController<GatewayLogEntry>.broadcast();

  IOSink? _sink;
  Future<void> _chain = Future<void>.value();
  bool _broken = false;

  Stream<GatewayLogEntry> get stream => _controller.stream;

  void add(String message, {GatewayLogLevel level = GatewayLogLevel.info}) {
    final entry = GatewayLogEntry(DateTime.now(), level, message);
    entries.add(entry);
    if (entries.length > maxEntries) {
      entries.removeRange(0, entries.length - maxEntries);
    }
    _controller.add(entry);
    _append(entry);
  }

  void info(String m) => add(m);
  void warn(String m) => add(m, level: GatewayLogLevel.warn);
  void error(String m) => add(m, level: GatewayLogLevel.error);
  void success(String m) => add(m, level: GatewayLogLevel.success);

  void _append(GatewayLogEntry e) {
    if (_broken) return;
    _chain = _chain.then((_) async {
      try {
        _sink ??= File(filePath).openWrite(mode: FileMode.append);
        _sink!.writeln(
          '${e.time.toIso8601String()} [${e.levelText}] ${e.message}',
        );
      } catch (_) {
        _broken = true;
      }
    });
  }

  /// 服务重启时清空旧日志文件。
  Future<void> resetForRestart() async {
    try {
      await _sink?.flush();
      await _sink?.close();
    } catch (_) {}
    _sink = null;
    try {
      final f = File(filePath);
      await f.parent.create(recursive: true);
      await f.writeAsString(
        '${DateTime.now().toIso8601String()} [INFO] ==== 日志已清空 ====\n',
      );
    } catch (_) {}
  }

  Future<void> flush() async {
    try {
      await _chain;
    } catch (_) {}
    try {
      await _sink?.flush();
    } catch (_) {}
  }

  /// 供“导出/打开目录”使用
  Future<String> readFile() async {
    try {
      return await File(filePath).readAsString();
    } catch (_) {
      return '';
    }
  }

  String encodeJsonLine(GatewayLogEntry e) => jsonEncode({
        'time': e.time.toIso8601String(),
        'level': e.levelText,
        'message': e.message,
      });
}
