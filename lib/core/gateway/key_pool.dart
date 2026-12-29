import 'dart:math';

/// 一条 Key / 账号。
class GatewayKey {
  GatewayKey(
    this.key, {
    this.provider,
    this.source = 'config',
    this.label = '',
  });

  final String key;

  /// opencode 账号所属 provider（自定义 OpenAI provider 为 null）。
  final String? provider;

  final String source;
  final String label;

  DateTime? coolingUntil;
  String? coolingReason;
  int success = 0;
  int failures = 0;
  int rate429 = 0;
  DateTime? lastUsedAt;

  bool get cooling =>
      coolingUntil != null && coolingUntil!.isAfter(DateTime.now());

  int get coolingLeftSeconds {
    final t = coolingUntil;
    if (t == null) return 0;
    final d = t.difference(DateTime.now()).inSeconds;
    return d > 0 ? d : 0;
  }

  String get masked {
    if (key.length <= 10) return key;
    return '${key.substring(0, 6)}…${key.substring(key.length - 4)}';
  }

  String get statusText {
    if (cooling) return '冷却 ${coolingLeftSeconds}s';
    return '可用';
  }

  void clearCooldown() {
    coolingUntil = null;
    coolingReason = null;
  }
}

/// Key / 账号池：按 provider 亲和挑选、冷却、统计。
class GatewayKeyPool {
  final List<GatewayKey> keys = [];
  final Random _rand = Random();

  int get length => keys.length;

  void replaceAll(List<GatewayKey> next) {
    keys
      ..clear()
      ..addAll(next);
  }

  /// 追加（去重，同 key 同 provider 视为同一条）。
  int addAll(Iterable<GatewayKey> next) {
    var added = 0;
    for (final k in next) {
      final exists = keys.any(
        (e) => e.key == k.key && e.provider == k.provider,
      );
      if (exists) continue;
      keys.add(k);
      added++;
    }
    return added;
  }

  void remove(GatewayKey k) => keys.remove(k);

  void clear() => keys.clear();

  /// 某 provider 的全部账号（provider 为空表示通配）。
  List<GatewayKey> forProvider(String? provider) => keys
      .where((k) => provider == null || k.provider == null || k.provider == provider)
      .toList();

  /// 选一个可用账号：排除 exclude 内的、冷却中的；优先最久未用。
  GatewayKey? pick({
    String? provider,
    Set<String> exclude = const {},
    bool ignoreCooldown = false,
  }) {
    final pool = forProvider(provider).where((k) {
      if (exclude.contains(k.key)) return false;
      if (!ignoreCooldown && k.cooling) return false;
      return true;
    }).toList();
    if (pool.isEmpty) return null;
    pool.sort((a, b) {
      final at = a.lastUsedAt;
      final bt = b.lastUsedAt;
      if (at == null && bt == null) return 0;
      if (at == null) return -1;
      if (bt == null) return 1;
      return at.compareTo(bt);
    });
    // 前两名随机一下，避免所有请求都压在同一条
    final head = pool.take(min(2, pool.length)).toList();
    final chosen = head[_rand.nextInt(head.length)];
    chosen.lastUsedAt = DateTime.now();
    return chosen;
  }

  void markSuccess(GatewayKey k) {
    k.success++;
    k.failures = 0;
    k.clearCooldown();
  }

  void markFailure(GatewayKey k, {Duration? cooldown, String? reason}) {
    k.failures++;
    if (cooldown != null) {
      k.coolingUntil = DateTime.now().add(cooldown);
      k.coolingReason = reason;
    }
  }

  void markRateLimited(GatewayKey k, Duration cooldown, [String? reason]) {
    k.rate429++;
    k.coolingUntil = DateTime.now().add(cooldown);
    k.coolingReason = reason ?? 'rate limit';
  }

  int resetRateLimits() {
    for (final k in keys) {
      k.clearCooldown();
      k.rate429 = 0;
      k.failures = 0;
    }
    return keys.length;
  }
}
