import 'dart:io';

/// server_hub 私有数据目录（~/.server_hub）。
///
/// 内置引擎沿用各自的历史目录（nim_server 用 ~/.nim_server、
/// commandcode_server 用 ~/.commandcode_server），这样老用户的 Key / 配置
/// 直接继承；这里只放 hub 自己的东西：provider 注册表、opencode_server 与
/// 自定义 provider 的配置 / 日志。
class HubPaths {
  HubPaths._();

  static String get homeDir =>
      Platform.environment['HOME'] ??
      Platform.environment['USERPROFILE'] ??
      Directory.current.path;

  /// 覆盖数据目录（便携模式 / 测试用）。
  static String? rootOverride;

  static String get dataDir => rootOverride ?? '$homeDir/.server_hub';

  /// provider 注册表（顺序、id、名称、kind）
  static String get registryFile => '$dataDir/providers.json';

  static String providerDir(String id) => '$dataDir/providers/$id';

  static String providerConfig(String id) => '${providerDir(id)}/config.json';

  static String providerLog(String id) => '${providerDir(id)}/proxy.log';

  static String providerModelsCache(String id) =>
      '${providerDir(id)}/models_cache.json';

  /// hub 自己抓的一份 models.dev 目录（比 opencode 缓存新，优先于它使用）。
  static String get modelsDevCatalog => '$dataDir/models_dev.json';

  /// opencode 自身的登录态（opencode CLI 写入，只读）
  static String get opencodeAuthFile {
    final candidates = [
      '$homeDir/.local/share/opencode/auth.json',
      '$homeDir/.opencode/auth.json',
      '$homeDir/Library/Application Support/opencode/auth.json',
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return candidates.first;
  }

  /// opencode 的 models.dev 目录缓存（只读）
  static String get opencodeModelsCache {
    final candidates = [
      '$homeDir/.cache/opencode/models.json',
      '$homeDir/.opencode/models.json',
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return candidates.first;
  }

  /// opencode 配置文件（opencode.json / opencode.jsonc）
  static String get opencodeConfigFile {
    final candidates = [
      '$homeDir/.config/opencode/opencode.jsonc',
      '$homeDir/.config/opencode/opencode.json',
      '${Directory.current.path}/opencode.jsonc',
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return candidates.first;
  }

  static Future<void> ensureDataDirs() async {
    try {
      await Directory(dataDir).create(recursive: true);
    } catch (_) {}
  }

  static Future<void> ensureProviderDir(String id) async {
    try {
      await Directory(providerDir(id)).create(recursive: true);
    } catch (_) {}
  }

  static Future<bool> openDir(String path) async {
    if (!await Directory(path).exists()) return false;
    try {
      if (Platform.isMacOS) {
        await Process.start('open', [path], mode: ProcessStartMode.detached);
      } else if (Platform.isWindows) {
        await Process.start('explorer', [path], mode: ProcessStartMode.detached);
      } else {
        await Process.start('xdg-open', [path], mode: ProcessStartMode.detached);
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}
