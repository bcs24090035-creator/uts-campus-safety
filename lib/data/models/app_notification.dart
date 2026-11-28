/// Kind of notification. Matches the Notifications screen's
/// `CampusNotificationKind { received, inProgress, resolved }`.
enum NotificationKind {
  received('received'),
  inProgress('in_progress'),
  resolved('resolved');

  const NotificationKind(this.dbValue);
  final String dbValue;

  static NotificationKind fromDb(String value) => NotificationKind.values.firstWhere(
        (k) => k.dbValue == value,
        orElse: () => throw FormatException('Unknown notification kind: $value'),
      );
}

/// One row of `public.notifications`. Rows are created by the database when
/// a report is submitted or its status changes; the app only reads them and
/// marks them as read.
class AppNotification {
  const AppNotification({
    required this.id,
    required this.reportId,
    required this.kind,
    required this.title,
    required this.message,
    required this.isRead,
    required this.createdAt,
  });

  final String id;
  final String? reportId;
  final NotificationKind kind;
  final String title;
  final String message;
  final bool isRead;
  final DateTime createdAt;

  static const String selectColumns =
      'id, report_id, kind, title, message, is_read, created_at';

  factory AppNotification.fromJson(Map<String, dynamic> json) => AppNotification(
        id: json['id'] as String,
        reportId: json['report_id'] as String?,
        kind: NotificationKind.fromDb(json['kind'] as String),
        title: json['title'] as String,
        message: json['message'] as String,
        isRead: json['is_read'] as bool,
        createdAt: DateTime.parse(json['created_at'] as String),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'report_id': reportId,
        'kind': kind.dbValue,
        'title': title,
        'message': message,
        'is_read': isRead,
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}
