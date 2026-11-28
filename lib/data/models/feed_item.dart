import 'report_category.dart';
import 'report_status.dart';

/// One anonymised report in the Campus Feed (from `get_campus_feed()`).
///
/// It deliberately has NO reporter, GPS or photo/video fields: other
/// students only ever see this summary (MIGRATION_0004_PROPOSAL.md, D3/D4).
class FeedItem {
  const FeedItem({
    required this.id,
    required this.reportCode,
    required this.category,
    required this.campusArea,
    required this.locationDetail,
    required this.description,
    required this.status,
    required this.createdAt,
    required this.noticedCount,
    required this.noticedByMe,
    required this.commentCount,
    required this.isMine,
  });

  final String id;
  final String reportCode;
  final ReportCategory category;
  final String campusArea;
  final String? locationDetail;
  final String description;
  final ReportStatus status;
  final DateTime createdAt;

  /// "I also noticed" total, and whether the current user pressed it.
  final int noticedCount;
  final bool noticedByMe;
  final int commentCount;

  /// True for the current user's own report.
  final bool isMine;

  /// Feed card title, e.g. "Lighting".
  String get title => category.label;

  /// Feed card location, e.g. "Library · Level 2".
  String get locationLabel {
    final detail = locationDetail?.trim();
    return (detail == null || detail.isEmpty) ? campusArea : '$campusArea · $detail';
  }

  factory FeedItem.fromJson(Map<String, dynamic> json) => FeedItem(
        id: json['id'] as String,
        reportCode: json['report_code'] as String,
        category: ReportCategory.fromDb(json['category'] as String),
        campusArea: json['campus_area'] as String,
        locationDetail: json['location_detail'] as String?,
        description: json['description'] as String,
        status: ReportStatus.fromDb(json['status'] as String),
        createdAt: DateTime.parse(json['created_at'] as String),
        noticedCount: (json['noticed_count'] as num).toInt(),
        noticedByMe: json['noticed_by_me'] as bool,
        commentCount: (json['comment_count'] as num).toInt(),
        isMine: json['is_mine'] as bool,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'report_code': reportCode,
        'category': category.dbValue,
        'campus_area': campusArea,
        'location_detail': locationDetail,
        'description': description,
        'status': status.dbValue,
        'created_at': createdAt.toUtc().toIso8601String(),
        'noticed_count': noticedCount,
        'noticed_by_me': noticedByMe,
        'comment_count': commentCount,
        'is_mine': isMine,
      };

  FeedItem copyWith({int? noticedCount, bool? noticedByMe, int? commentCount}) => FeedItem(
        id: id,
        reportCode: reportCode,
        category: category,
        campusArea: campusArea,
        locationDetail: locationDetail,
        description: description,
        status: status,
        createdAt: createdAt,
        noticedCount: noticedCount ?? this.noticedCount,
        noticedByMe: noticedByMe ?? this.noticedByMe,
        commentCount: commentCount ?? this.commentCount,
        isMine: isMine,
      );
}
