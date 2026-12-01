class FamilyMirrorRecord {
  const FamilyMirrorRecord({
    required this.kind,
    required this.id,
    required this.revision,
    required this.deleted,
    this.payload,
    this.mirrorId,
  });
  final String kind;
  final String id;
  final int revision;
  final bool deleted;
  final Map<String, dynamic>? payload;
  final String? mirrorId;
  Map<String, Object?> toJson() => {
    'kind': kind,
    'id': id,
    'revision': revision,
    'deleted': deleted,
    'payload': payload,
  };
}
