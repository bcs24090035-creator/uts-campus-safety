/// Moderation state of a comment (`report_comments.status`, migration 0005).
/// Matches Web Admin v2.3 "Needs review / Visible / Hidden".
enum CommentStatus {
  needsReview('needs_review', 'Needs review'),
  visible('visible', 'Visible'),
  hidden('hidden', 'Hidden');

  const CommentStatus(this.dbValue, this.label);
  final String dbValue;
  final String label;

  static CommentStatus fromDb(String? value) => CommentStatus.values.firstWhere(
      (s) => s.dbValue == value,
      orElse: () => CommentStatus.visible);
}

/// One comment from `get_report_comments()` (student app).
///
/// Authors are anonymous (D5): [authorLabel] is "You", "Campus Safety Team"
/// (admins) or "Student". There is no author id on purpose. Hidden comments
/// (and replies under them) are never returned to students.
class ReportComment {
  const ReportComment({
    required this.id,
    required this.body,
    required this.createdAt,
    required this.authorLabel,
    required this.isStaff,
    required this.isMine,
    required this.helpfulCount,
    required this.helpfulByMe,
    this.parentId,
    this.replyTo,
    this.status = CommentStatus.visible,
  });

  static const int maxLength = 500;

  final String id;
  final String body;
  final DateTime createdAt;
  final String authorLabel;

  /// Show the staff badge.
  final bool isStaff;

  /// Own comment: can delete, cannot mark as Helpful.
  final bool isMine;
  final int helpfulCount;
  final bool helpfulByMe;

  /// Set for replies: the comment this one answers.
  final String? parentId;

  /// Author label of the parent, e.g. "Student" -> "Reply to Student".
  final String? replyTo;

  /// needsReview or visible (students never receive hidden ones).
  final CommentStatus status;

  bool get isReply => parentId != null;

  factory ReportComment.fromJson(Map<String, dynamic> json) => ReportComment(
        id: json['id'] as String,
        body: json['body'] as String,
        createdAt: DateTime.parse(json['created_at'] as String),
        authorLabel: json['author_label'] as String,
        isStaff: json['is_staff'] as bool,
        isMine: json['is_mine'] as bool,
        helpfulCount: (json['helpful_count'] as num).toInt(),
        helpfulByMe: json['helpful_by_me'] as bool,
        parentId: json['parent_id'] as String?,
        replyTo: json['reply_to'] as String?,
        status: CommentStatus.fromDb(json['status'] as String?),
      );
}

/// One row of `admin_list_comments()` (Web Admin "Comments moderation").
/// Admins see the author's email for accountability.
class ModerationComment {
  const ModerationComment({
    required this.id,
    required this.reportId,
    required this.reportCode,
    required this.category,
    required this.body,
    required this.createdAt,
    required this.status,
    required this.isStaff,
    required this.authorLabel,
    required this.authorEmail,
    required this.helpfulCount,
    this.parentId,
    this.replyTo,
  });

  final String id;
  final String reportId;
  final String reportCode;

  /// Database category value, e.g. `lighting` (use ReportCategory.fromDb).
  final String category;
  final String body;
  final DateTime createdAt;
  final CommentStatus status;
  final bool isStaff;
  final String authorLabel;
  final String? authorEmail;
  final int helpfulCount;
  final String? parentId;
  final String? replyTo;

  factory ModerationComment.fromJson(Map<String, dynamic> json) => ModerationComment(
        id: json['id'] as String,
        reportId: json['report_id'] as String,
        reportCode: json['report_code'] as String,
        category: json['category'] as String,
        body: json['body'] as String,
        createdAt: DateTime.parse(json['created_at'] as String),
        status: CommentStatus.fromDb(json['status'] as String),
        isStaff: json['is_staff'] as bool,
        authorLabel: json['author_label'] as String,
        authorEmail: json['author_email'] as String?,
        helpfulCount: (json['helpful_count'] as num).toInt(),
        parentId: json['parent_id'] as String?,
        replyTo: json['reply_to'] as String?,
      );
}
