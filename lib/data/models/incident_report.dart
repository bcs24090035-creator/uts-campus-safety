import 'report_category.dart';
import 'report_status.dart';

/// Where a report's coordinates came from (`incident_reports.location_source`).
enum LocationSource {
  gps('gps'),
  map('map'),
  none('none');

  const LocationSource(this.dbValue);
  final String dbValue;

  static LocationSource fromDb(String? value) => LocationSource.values
      .firstWhere((s) => s.dbValue == value, orElse: () => LocationSource.none);
}

/// Campus Feed review state (`incident_reports.feed_status`, migration 0005).
/// Matches Web Admin v2.3 "Awaiting review / Published / Hidden".
enum FeedStatus {
  awaitingReview('awaiting_review', 'Awaiting review'),
  published('published', 'Published'),
  hidden('hidden', 'Hidden');

  const FeedStatus(this.dbValue, this.label);
  final String dbValue;
  final String label;

  static FeedStatus fromDb(String? value) => FeedStatus.values.firstWhere(
      (s) => s.dbValue == value,
      orElse: () => FeedStatus.awaitingReview);
}

/// One row of `public.incident_reports`.
///
/// This class IS the shared data contract. Member 2 (Dashboard), Member 3
/// (Submit Incident) and Member 5 (offline cache) should all use it instead
/// of reading raw maps.
class IncidentReport {
  const IncidentReport({
    required this.id,
    required this.reporterId,
    required this.category,
    required this.description,
    required this.latitude,
    required this.longitude,
    required this.photoPath,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    this.reportCode,
    this.campusArea,
    this.locationDetail,
    this.locationSource = LocationSource.none,
    this.feedStatus = FeedStatus.awaitingReview,
  });

  final String id;
  final String reporterId;
  final ReportCategory category;
  final String description;

  /// GPS / map coordinates. Since migration 0004 these are OPTIONAL:
  /// both are null when the student only gave a text location.
  final double? latitude;
  final double? longitude;

  /// Path inside the private `report-photos` bucket (NOT a URL): the FIRST
  /// photo, kept for older screens. All photos/videos are in
  /// `IncidentReportRepository.fetchAttachments()`.
  final String? photoPath;
  final ReportStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// Human-friendly Report ID shown in the app, e.g. `CSR-2026-0001`.
  /// Null only for data cached before migration 0004.
  final String? reportCode;

  /// The Campus Area chosen in the form, exactly as sent by the app.
  final String? campusArea;

  /// The optional "Specific Location" typed by the student.
  final String? locationDetail;
  final LocationSource locationSource;

  /// Campus Feed review state, set by admins in the Web Admin.
  final FeedStatus feedStatus;

  /// True when an admin removed the report from the Campus Feed.
  bool get feedHidden => feedStatus == FeedStatus.hidden;

  bool get hasCoordinates => latitude != null && longitude != null;

  /// Text location for display: "Library · Level 2, near lift".
  String get locationLabel {
    final parts = [
      if (campusArea != null && campusArea!.trim().isNotEmpty) campusArea!.trim(),
      if (locationDetail != null && locationDetail!.trim().isNotEmpty) locationDetail!.trim(),
    ];
    return parts.isEmpty ? 'Location not specified' : parts.join(' · ');
  }

  /// Short ID for display: the Report ID, or the start of the UUID for
  /// data cached before migration 0004.
  String get displayId => reportCode ?? id.substring(0, 8).toUpperCase();

  /// Columns to request from the REST API (keeps responses small and explicit).
  static const String selectColumns =
      'id, reporter_id, category, description, latitude, longitude, '
      'photo_path, status, created_at, updated_at, report_code, campus_area, '
      'location_detail, location_source, feed_status';

  factory IncidentReport.fromJson(Map<String, dynamic> json) {
    return IncidentReport(
      id: json['id'] as String,
      reporterId: json['reporter_id'] as String,
      category: ReportCategory.fromDb(json['category'] as String),
      description: json['description'] as String,
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
      photoPath: json['photo_path'] as String?,
      status: ReportStatus.fromDb(json['status'] as String),
      createdAt: DateTime.parse(json['created_at'] as String),
      updatedAt: DateTime.parse(json['updated_at'] as String),
      reportCode: json['report_code'] as String?,
      campusArea: json['campus_area'] as String?,
      locationDetail: json['location_detail'] as String?,
      locationSource: LocationSource.fromDb(json['location_source'] as String?),
      // feed_hidden: data cached between migrations 0004 and 0005.
      feedStatus: json['feed_status'] != null
          ? FeedStatus.fromDb(json['feed_status'] as String)
          : (json['feed_hidden'] == true ? FeedStatus.hidden : FeedStatus.awaitingReview),
    );
  }

  /// Full representation, e.g. for caching in SQLite (Member 5).
  Map<String, dynamic> toJson() => {
        'id': id,
        'reporter_id': reporterId,
        'category': category.dbValue,
        'description': description,
        'latitude': latitude,
        'longitude': longitude,
        'photo_path': photoPath,
        'status': status.dbValue,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        'report_code': reportCode,
        'campus_area': campusArea,
        'location_detail': locationDetail,
        'location_source': locationSource.dbValue,
        'feed_status': feedStatus.dbValue,
      };

  IncidentReport copyWith({
    ReportStatus? status,
    DateTime? updatedAt,
    FeedStatus? feedStatus,
  }) {
    return IncidentReport(
      id: id,
      reporterId: reporterId,
      category: category,
      description: description,
      latitude: latitude,
      longitude: longitude,
      photoPath: photoPath,
      status: status ?? this.status,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      reportCode: reportCode,
      campusArea: campusArea,
      locationDetail: locationDetail,
      locationSource: locationSource,
      feedStatus: feedStatus ?? this.feedStatus,
    );
  }
}

/// Data a student sends when creating a report.
/// Only these columns are allowed by the database (migrations 0002 + 0004).
class NewIncidentReport {
  const NewIncidentReport({
    required this.category,
    required this.description,
    required this.campusArea,
    this.locationDetail,
    this.latitude,
    this.longitude,
    this.locationSource,
    this.photoPath,
  });

  final ReportCategory category;
  final String description;

  /// Required: the value chosen in the "Campus Area" dropdown.
  final String campusArea;

  /// Optional: the "Specific Location" text field.
  final String? locationDetail;

  /// Optional: both set (GPS or map pick) or both null (text location only).
  final double? latitude;
  final double? longitude;

  /// `gps` or `map` when coordinates are given. If left null, the database
  /// uses `gps` when there are coordinates and `none` otherwise.
  final LocationSource? locationSource;

  /// Usually left null: `IncidentReportRepository.createReportWithMedia()`
  /// fills it with the first uploaded photo.
  final String? photoPath;

  /// Validation that mirrors the database CHECK constraints, so the form can
  /// show a friendly message before calling the API. Returns null if valid.
  String? validate() {
    final text = description.trim();
    if (text.length < 5) return 'Description must be at least 5 characters.';
    if (text.length > 1000) return 'Description must be at most 1000 characters.';
    final area = campusArea.trim();
    if (area.isEmpty) return 'Please choose a Campus Area.';
    if (area.length > 80) return 'Campus Area must be at most 80 characters.';
    if ((locationDetail?.length ?? 0) > 120) {
      return 'Specific Location must be at most 120 characters.';
    }
    if ((latitude == null) != (longitude == null)) {
      return 'Location coordinates are incomplete. Please try GPS or the map again.';
    }
    if (latitude != null && (latitude! < -90 || latitude! > 90)) return 'Invalid latitude.';
    if (longitude != null && (longitude! < -180 || longitude! > 180)) return 'Invalid longitude.';
    if (latitude == null && locationSource != null && locationSource != LocationSource.none) {
      return 'GPS/map was selected but no coordinates were captured.';
    }
    if (latitude != null && locationSource == LocationSource.none) {
      return 'Coordinates were given, so the location source must be GPS or map.';
    }
    return null;
  }

  NewIncidentReport copyWith({String? photoPath}) => NewIncidentReport(
        category: category,
        description: description,
        campusArea: campusArea,
        locationDetail: locationDetail,
        latitude: latitude,
        longitude: longitude,
        locationSource: locationSource,
        photoPath: photoPath ?? this.photoPath,
      );

  /// Body for `POST /rest/v1/incident_reports`.
  /// reporter_id, status and report_code are NOT sent: the database fills them in.
  Map<String, dynamic> toInsertJson() {
    final detail = locationDetail?.trim();
    return {
      'category': category.dbValue,
      'description': description.trim(),
      'campus_area': campusArea.trim(),
      if (detail != null && detail.isNotEmpty) 'location_detail': detail,
      if (latitude != null) 'latitude': latitude,
      if (longitude != null) 'longitude': longitude,
      'location_source': latitude == null
          ? LocationSource.none.dbValue
          : (locationSource ?? LocationSource.gps).dbValue,
      if (photoPath != null) 'photo_path': photoPath,
    };
  }
}
