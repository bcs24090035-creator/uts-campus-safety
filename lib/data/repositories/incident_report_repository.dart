import 'dart:math';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/supabase_config.dart';
import '../models/incident_report.dart';
import '../models/report_attachment.dart';
import '../models/report_status.dart';
import 'repository_exception.dart';

/// The agreed Supabase-backed repository for incident reports.
///
/// Every method maps to ONE Supabase Data REST API call (see
/// docs/backend/API_CONTRACT.md). Security is enforced by RLS in the
/// database, so the same methods are safe for both students and admins:
/// a student calling [fetchReports] simply receives only their own rows.
class IncidentReportRepository {
  IncidentReportRepository([SupabaseClient? client])
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  static const String _table = 'incident_reports';

  // ------------------------------------------------------------------
  // READ
  // ------------------------------------------------------------------

  /// Newest first. Student -> own reports only. Admin -> all reports.
  /// [status] filters by one status (Web Admin filter chips).
  /// [feedStatus] filters by Campus Feed review state (Web Admin
  /// "Campus Feed Management": Awaiting review / Published / Hidden).
  /// [limit]/[offset] give simple paging.
  Future<List<IncidentReport>> fetchReports({
    ReportStatus? status,
    FeedStatus? feedStatus,
    int limit = 50,
    int offset = 0,
  }) async {
    try {
      var query =
          _client.from(_table).select(IncidentReport.selectColumns);
      if (status != null) {
        query = query.eq('status', status.dbValue);
      }
      if (feedStatus != null) {
        query = query.eq('feed_status', feedStatus.dbValue);
      }
      final rows = await query
          .order('created_at', ascending: false)
          .range(offset, offset + limit - 1);
      return rows.map(IncidentReport.fromJson).toList();
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// Only the current user's own reports (Student "My Reports" screen).
  /// Admins also use [fetchReports]; this explicit filter makes the
  /// student screen correct even if the user happens to be an admin.
  Future<List<IncidentReport>> fetchMyReports({int limit = 50}) async {
    final uid = _requireUserId();
    try {
      final rows = await _client
          .from(_table)
          .select(IncidentReport.selectColumns)
          .eq('reporter_id', uid)
          .order('created_at', ascending: false)
          .limit(limit);
      return rows.map(IncidentReport.fromJson).toList();
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// One report by id (Report Details screen).
  Future<IncidentReport> fetchReport(String id) async {
    try {
      final row = await _client
          .from(_table)
          .select(IncidentReport.selectColumns)
          .eq('id', id)
          .single();
      return IncidentReport.fromJson(row);
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// Counts per status for dashboard cards, e.g. {pending: 3, ...}.
  Future<Map<ReportStatus, int>> countByStatus() async {
    try {
      final rows = await _client.from(_table).select('status');
      final counts = {for (final s in ReportStatus.values) s: 0};
      for (final row in rows) {
        final s = ReportStatus.fromDb(row['status'] as String);
        counts[s] = counts[s]! + 1;
      }
      return counts;
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  // ------------------------------------------------------------------
  // CREATE (student)
  // ------------------------------------------------------------------

  /// Uploads a photo into the private bucket under `<user-id>/...` and
  /// returns the storage path to put in [NewIncidentReport.photoPath].
  Future<String> uploadPhoto(Uint8List bytes, {String extension = 'jpg'}) async {
    final uid = _requireUserId();
    final ext = extension.toLowerCase().replaceAll('.', '');
    final contentType = switch (ext) {
      'png' => 'image/png',
      'webp' => 'image/webp',
      'jpg' || 'jpeg' => 'image/jpeg',
      _ => throw const RepositoryException(
          'Only JPG, PNG or WEBP photos are allowed.'),
    };
    if (bytes.lengthInBytes > 5 * 1024 * 1024) {
      throw const RepositoryException('Photo must be smaller than 5 MB.');
    }
    final fileName =
        '${DateTime.now().millisecondsSinceEpoch}_${Random().nextInt(1000000)}.$ext';
    final path = '$uid/$fileName';
    try {
      await _client.storage.from(SupabaseConfig.photoBucket).uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(contentType: contentType, upsert: false),
          );
      return path;
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// Creates a report. The database sets reporter_id = current user and
  /// status = 'pending'. Returns the saved row.
  Future<IncidentReport> createReport(NewIncidentReport report) async {
    final problem = report.validate();
    if (problem != null) throw RepositoryException(problem);
    _requireUserId();
    try {
      final row = await _client
          .from(_table)
          .insert(report.toInsertJson())
          .select(IncidentReport.selectColumns)
          .single();
      return IncidentReport.fromJson(row);
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  // ------------------------------------------------------------------
  // UPDATE (admin only - enforced by RLS)
  // ------------------------------------------------------------------

  /// Changes the status of a report. Only admins succeed; for anyone else
  /// the database changes 0 rows and this throws a [RepositoryException].
  Future<IncidentReport> updateStatus(
      String reportId, ReportStatus newStatus) async {
    try {
      final row = await _client
          .from(_table)
          .update({'status': newStatus.dbValue})
          .eq('id', reportId)
          .select(IncidentReport.selectColumns)
          .maybeSingle();
      if (row == null) {
        throw const RepositoryException(
            'You are not allowed to change this report status.');
      }
      return IncidentReport.fromJson(row);
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  // ------------------------------------------------------------------
  // PHOTO VIEWING
  // ------------------------------------------------------------------

  /// Short-lived signed URL for a private photo (default 1 hour).
  /// Returns null if the report has no photo.
  Future<String?> photoUrl(String? photoPath,
      {Duration expiresIn = const Duration(hours: 1)}) async {
    if (photoPath == null || photoPath.isEmpty) return null;
    try {
      return await _client.storage
          .from(SupabaseConfig.photoBucket)
          .createSignedUrl(photoPath, expiresIn.inSeconds);
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  // ------------------------------------------------------------------
  // MULTI-MEDIA (migration 0004): up to 3 photos + 1 video per report
  // ------------------------------------------------------------------

  /// Uploads a video into the private `report-videos` bucket under
  /// `<user-id>/...` and returns its storage path.
  Future<String> uploadVideo(Uint8List bytes, {String extension = 'mp4'}) =>
      _uploadMedia(AttachmentKind.video,
          MediaUpload(bytes: bytes, extension: extension));

  /// Full submit flow for the "Report an Issue" form (Member 3):
  ///   1. checks counts/sizes/types (same limits as the database),
  ///   2. uploads the photos and the video,
  ///   3. creates the report (first photo also saved in `photo_path`),
  ///   4. records every file in `report_attachments`.
  /// If saving the report fails, the files just uploaded are deleted again,
  /// so a retry starts clean. Returns the saved report.
  Future<IncidentReport> createReportWithMedia(
    NewIncidentReport draft, {
    List<MediaUpload> photos = const [],
    MediaUpload? video,
  }) async {
    final problem = draft.validate() ?? _validateMedia(photos, video);
    if (problem != null) throw RepositoryException(problem);
    _requireUserId();

    final uploaded = <({AttachmentKind kind, String path, MediaUpload file, int position})>[];
    IncidentReport? saved;
    try {
      for (var i = 0; i < photos.length; i++) {
        final path = await _uploadMedia(AttachmentKind.photo, photos[i]);
        uploaded.add((kind: AttachmentKind.photo, path: path, file: photos[i], position: i));
      }
      if (video != null) {
        final path = await _uploadMedia(AttachmentKind.video, video);
        uploaded.add((kind: AttachmentKind.video, path: path, file: video, position: 0));
      }

      final firstPhoto = uploaded
          .where((u) => u.kind == AttachmentKind.photo)
          .map((u) => u.path)
          .firstOrNull;
      final report = await createReport(draft.copyWith(photoPath: firstPhoto));
      saved = report;

      if (uploaded.isNotEmpty) {
        await _client.from('report_attachments').insert([
          for (final u in uploaded)
            {
              'report_id': report.id,
              'kind': u.kind.dbValue,
              'storage_path': u.path,
              'mime_type': _mimeFor(u.kind, u.file.normalizedExtension),
              'size_bytes': u.file.bytes.lengthInBytes,
              if (u.file.durationSeconds != null)
                'duration_seconds': u.file.durationSeconds,
              'position': u.position,
            },
        ]);
      }
      return report;
    } catch (e) {
      if (saved != null) {
        // The report itself is saved; only the media list failed. Don't
        // delete files: the first photo is already linked to the report.
        throw RepositoryException(
            'Your report ${saved.displayId} was saved, but some photos/videos '
            'could not be attached. Please contact the campus safety team.',
            cause: e);
      }
      await _deleteUnusedUploads(uploaded.map((u) => (u.kind, u.path)));
      throw RepositoryException.from(e);
    }
  }

  /// All photos/videos of a report, photos first in their saved order.
  /// Students get their own reports' media only; admins get all.
  Future<List<ReportAttachment>> fetchAttachments(String reportId) async {
    try {
      final rows = await _client
          .from('report_attachments')
          .select(ReportAttachment.selectColumns)
          .eq('report_id', reportId)
          .order('kind', ascending: true) // 'photo' < 'video'
          .order('position', ascending: true);
      return rows.map(ReportAttachment.fromJson).toList();
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// Short-lived signed URL for a private photo or video (default 1 hour).
  Future<String> attachmentUrl(ReportAttachment attachment,
      {Duration expiresIn = const Duration(hours: 1)}) async {
    try {
      return await _client.storage
          .from(attachment.kind.bucket)
          .createSignedUrl(attachment.storagePath, expiresIn.inSeconds);
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// Admin only: hide or show a report in the Campus Feed.
  Future<IncidentReport> setFeedHidden(String reportId, bool hidden) =>
      setFeedStatus(reportId, hidden ? FeedStatus.hidden : FeedStatus.published);

  /// Admin only: Campus Feed review action (Web Admin v2.3 "Publish" /
  /// "Hide"). Every change is written to the audit log by the database.
  Future<IncidentReport> setFeedStatus(String reportId, FeedStatus status) async {
    try {
      final row = await _client
          .from(_table)
          .update({'feed_status': status.dbValue})
          .eq('id', reportId)
          .select(IncidentReport.selectColumns)
          .maybeSingle();
      if (row == null) {
        throw const RepositoryException(
            'You are not allowed to change Feed visibility.');
      }
      return IncidentReport.fromJson(row);
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  String? _validateMedia(List<MediaUpload> photos, MediaUpload? video) {
    if (photos.length > MediaLimits.maxPhotos) {
      return 'Maximum ${MediaLimits.maxPhotos} photos.';
    }
    for (final p in photos) {
      if (!MediaLimits.photoTypes.containsKey(p.normalizedExtension)) {
        return 'Please choose a JPG, PNG or WEBP photo.';
      }
      if (p.bytes.lengthInBytes > MediaLimits.maxPhotoBytes) {
        return 'Each photo must be 5 MB or smaller.';
      }
    }
    if (video != null) {
      if (!MediaLimits.videoTypes.containsKey(video.normalizedExtension)) {
        return 'Please choose an MP4, MOV or WEBM video.';
      }
      if (video.bytes.lengthInBytes > MediaLimits.maxVideoBytes) {
        return 'Video must be 25 MB or smaller.';
      }
      final secs = video.durationSeconds;
      if (secs != null && secs > MediaLimits.maxVideoSeconds + 1) {
        return 'Video must be ${MediaLimits.maxVideoSeconds} seconds or shorter.';
      }
    }
    return null;
  }

  String _mimeFor(AttachmentKind kind, String ext) =>
      (kind == AttachmentKind.photo
          ? MediaLimits.photoTypes
          : MediaLimits.videoTypes)[ext]!;

  Future<String> _uploadMedia(AttachmentKind kind, MediaUpload file) async {
    final uid = _requireUserId();
    final ext = file.normalizedExtension;
    final types = kind == AttachmentKind.photo
        ? MediaLimits.photoTypes
        : MediaLimits.videoTypes;
    final contentType = types[ext];
    if (contentType == null) {
      throw RepositoryException(kind == AttachmentKind.photo
          ? 'Please choose a JPG, PNG or WEBP photo.'
          : 'Please choose an MP4, MOV or WEBM video.');
    }
    final limit = kind == AttachmentKind.photo
        ? MediaLimits.maxPhotoBytes
        : MediaLimits.maxVideoBytes;
    if (file.bytes.lengthInBytes > limit) {
      throw RepositoryException(kind == AttachmentKind.photo
          ? 'Each photo must be 5 MB or smaller.'
          : 'Video must be 25 MB or smaller.');
    }
    final path =
        '$uid/${DateTime.now().millisecondsSinceEpoch}_${Random().nextInt(1000000)}.$ext';
    try {
      await _client.storage.from(kind.bucket).uploadBinary(
            path,
            file.bytes,
            fileOptions: FileOptions(contentType: contentType, upsert: false),
          );
      return path;
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// Best effort: removes files that were uploaded but never attached to a
  /// saved report. Allowed by the "owner deletes unused file" policy.
  Future<void> _deleteUnusedUploads(
      Iterable<(AttachmentKind, String)> files) async {
    for (final kind in AttachmentKind.values) {
      final paths = [for (final f in files) if (f.$1 == kind) f.$2];
      if (paths.isEmpty) continue;
      try {
        await _client.storage.from(kind.bucket).remove(paths);
      } catch (_) {
        // Ignore: an unused file left behind is harmless and private.
      }
    }
  }

  String _requireUserId() {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) {
      throw const RepositoryException('Please log in first.');
    }
    return uid;
  }
}
