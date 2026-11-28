/// One row of `public.moderation_log` (migration 0005): who changed what.
/// Only admins can read it; rows are written by the database itself.
class ModerationLogEntry {
  const ModerationLogEntry({
    required this.id,
    required this.actorId,
    required this.action,
    required this.targetType,
    required this.targetId,
    required this.reportId,
    required this.fromValue,
    required this.toValue,
    required this.createdAt,
  });

  final String id;
  final String? actorId;

  /// report_status | feed_status | comment_status | staff_comment |
  /// staff_reply | comment_deleted
  final String action;

  /// report | comment
  final String targetType;
  final String targetId;
  final String? reportId;
  final String? fromValue;
  final String? toValue;
  final DateTime createdAt;

  static const String selectColumns =
      'id, actor_id, action, target_type, target_id, report_id, from_value, to_value, created_at';

  factory ModerationLogEntry.fromJson(Map<String, dynamic> json) => ModerationLogEntry(
        id: json['id'] as String,
        actorId: json['actor_id'] as String?,
        action: json['action'] as String,
        targetType: json['target_type'] as String,
        targetId: json['target_id'] as String,
        reportId: json['report_id'] as String?,
        fromValue: json['from_value'] as String?,
        toValue: json['to_value'] as String?,
        createdAt: DateTime.parse(json['created_at'] as String),
      );

  /// Short human text, e.g. "Feed: awaiting_review → published".
  String get summary => switch (action) {
        'report_status' => 'Status: $fromValue → $toValue',
        'feed_status' => 'Feed: $fromValue → $toValue',
        'comment_status' => 'Comment: $fromValue → $toValue',
        'staff_reply' => 'Staff reply: $toValue',
        'staff_comment' => 'Staff comment: $toValue',
        'comment_deleted' => 'Comment deleted',
        _ => action,
      };
}
