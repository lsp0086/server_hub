/// 新引擎（opencode_server / 自定义 provider）共用的模型描述。
class GatewayModel {
  GatewayModel({
    required this.id,
    required this.provider,
    required this.name,
    String? upstreamId,
    this.context = 0,
    this.free = false,
    this.kind = 'chat',
  }) : upstreamId = upstreamId ?? id;

  /// 客户端看到的模型名。opencode_server 用 `provider/model`，
  /// 自定义 provider 直接用上游模型 id。
  final String id;

  /// 上游 provider id（自定义 provider 为空）。
  final String provider;

  /// 上游真实模型 id。
  final String upstreamId;

  final String name;
  final int context;
  final bool free;

  /// chat / embedding / image
  final String kind;

  Map<String, dynamic> toJson() => {
        'id': id,
        'provider': provider,
        'upstreamId': upstreamId,
        'name': name,
        'context': context,
        'free': free,
        'kind': kind,
      };

  static GatewayModel fromJson(Map<String, dynamic> j) => GatewayModel(
        id: j['id'].toString(),
        provider: j['provider']?.toString() ?? '',
        upstreamId: j['upstreamId']?.toString(),
        name: j['name']?.toString() ?? j['id'].toString(),
        context: (j['context'] as num?)?.toInt() ?? 0,
        free: j['free'] as bool? ?? false,
        kind: j['kind']?.toString() ?? 'chat',
      );
}

/// 一次抓取模型的结果（含失败信息，界面直接展示）。
class GatewayModelSnapshot {
  GatewayModelSnapshot({
    required this.models,
    required this.refreshedAt,
    this.error,
    this.notes = const [],
  });

  final List<GatewayModel> models;
  final DateTime refreshedAt;
  final String? error;
  final List<String> notes;

  int get freeCount => models.where((m) => m.free).length;

  Map<String, dynamic> toJson() => {
        'models': models.map((m) => m.toJson()).toList(),
        'refreshedAt': refreshedAt.toIso8601String(),
        'error': error,
        'notes': notes,
      };

  static GatewayModelSnapshot fromJson(Map<String, dynamic> j) =>
      GatewayModelSnapshot(
        models: (j['models'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => GatewayModel.fromJson(e.cast<String, dynamic>()))
            .toList(),
        refreshedAt:
            DateTime.tryParse(j['refreshedAt']?.toString() ?? '') ??
                DateTime.now(),
        error: j['error']?.toString(),
        notes: (j['notes'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(),
      );
}
