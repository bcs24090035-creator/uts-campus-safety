import 'dart:typed_data';

/// Photo or video attached to a report (`public.report_attachments`).
enum AttachmentKind {
  photo('photo', 'report-photos'),
  video('video', 'report-videos');

  const AttachmentKind(this.dbValue, this.bucket);

  final String dbValue;

  /// Private Storage bucket that holds this kind of file.
  final String bucket;

  static AttachmentKind fromDb(String value) => AttachmentKind.values.firstWhere(
        (k) => k.dbValue == value,
        orElse: () => throw FormatException('Unknown attachment kind: $value'),
      );
}

/// Limits agreed in MIGRATION_0004_PROPOSAL.md (D6). They match the UI and
/// the database CHECK constraints.
class MediaLimits {
  MediaLimits._();

  static const int maxPhotos = 3;
  static const int maxVideos = 1;
  static const int maxPhotoBytes = 5 * 1024 * 1024;
  static const int maxVideoBytes = 25 * 1024 * 1024;
  static const int maxVideoSeconds = 30;

  static const Map<String, String> photoTypes = {
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'webp': 'image/webp',
  };

  static const Map<String, String> videoTypes = {
    'mp4': 'video/mp4',
    'mov': 'video/quicktime',
    'webm': 'video/webm',
  };
}

/// A file picked in the form, ready to upload.
class MediaUpload {
  const MediaUpload({
    required this.bytes,
    required this.extension,
    this.durationSeconds,
  });

  final Uint8List bytes;

  /// File extension without the dot, e.g. `jpg`, `png`, `mp4`.
  final String extension;

  /// Video length if known (videos only).
  final double? durationSeconds;

  String get normalizedExtension => extension.toLowerCase().replaceAll('.', '');
}

/// One row of `public.report_attachments`.
class ReportAttachment {
  const ReportAttachment({
    required this.id,
    required this.reportId,
    required this.kind,
    required this.storagePath,
    required this.mimeType,
    required this.sizeBytes,
    required this.position,
    required this.createdAt,
    this.durationSeconds,
  });

  final String id;
  final String reportId;
  final AttachmentKind kind;

  /// Path inside the private bucket for [kind] (NOT a URL). Use
  /// `IncidentReportRepository.attachmentUrl()` to get a viewable link.
  final String storagePath;
  final String mimeType;
  final int sizeBytes;
  final double? durationSeconds;

  /// Photo order 0-2 (videos are always 0).
  final int position;
  final DateTime createdAt;

  static const String selectColumns =
      'id, report_id, kind, storage_path, mime_type, size_bytes, '
      'duration_seconds, position, created_at';

  factory ReportAttachment.fromJson(Map<String, dynamic> json) => ReportAttachment(
        id: json['id'] as String,
        reportId: json['report_id'] as String,
        kind: AttachmentKind.fromDb(json['kind'] as String),
        storagePath: json['storage_path'] as String,
        mimeType: json['mime_type'] as String,
        sizeBytes: (json['size_bytes'] as num).toInt(),
        durationSeconds: (json['duration_seconds'] as num?)?.toDouble(),
        position: (json['position'] as num).toInt(),
        createdAt: DateTime.parse(json['created_at'] as String),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'report_id': reportId,
        'kind': kind.dbValue,
        'storage_path': storagePath,
        'mime_type': mimeType,
        'size_bytes': sizeBytes,
        'duration_seconds': durationSeconds,
        'position': position,
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}
