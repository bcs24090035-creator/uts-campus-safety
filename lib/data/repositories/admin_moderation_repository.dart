import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/incident_report.dart';
import '../models/moderation_log_entry.dart';
import '../models/report_comment.dart';
import 'incident_report_repository.dart';
import 'repository_exception.dart';

/// Totals for the Web Admin summary cards.
class ModerationCounts {
  const ModerationCounts({required this.feed, required this.comments});

  final Map<FeedStatus, int> feed;
  final Map<CommentStatus, int> comments;
}

/// Backend for Web Admin v2.3 "Campus Feed Management" and
/// "Comments moderation" (migration 0005). Admin accounts only: the database
/// rejects every call from a student with "permission denied".
class AdminModerationRepository {
  AdminModerationRepository([SupabaseClient? client])
      : _client = client ?? Supabase.instance.client,
        _reports = IncidentReportRepository(client ?? Supabase.instance.client);

  final SupabaseClient _client;
  final IncidentReportRepository _reports;

  // ---------------- Campus Feed Management ----------------

  /// Reports in one review state (e.g. the "Awaiting review" queue).
  Future<List<IncidentReport>> fetchFeedQueue(FeedStatus status,
          {int limit = 50, int offset = 0}) =>
      _reports.fetchReports(feedStatus: status, limit: limit, offset: offset);

  /// "Publish" button.
  Future<IncidentReport> publish(String reportId) =>
      _reports.setFeedStatus(reportId, FeedStatus.published);

  /// "Hide" button.
  Future<IncidentReport> hideFromFeed(String reportId) =>
      _reports.setFeedStatus(reportId, FeedStatus.hidden);

  /// "Return to review".
  Future<IncidentReport> returnToReview(String reportId) =>
      _reports.setFeedStatus(reportId, FeedStatus.awaitingReview);

  // ---------------- Comments moderation ----------------

  /// All comments (newest first), optionally one state only.
  Future<List<ModerationComment>> fetchComments(
      {CommentStatus? status, int limit = 50, int offset = 0}) async {
    try {
      final rows = await _client.rpc('admin_list_comments', params: {
        'p_status': status?.dbValue,
        'p_limit': limit,
        'p_offset': offset,
      }) as List<dynamic>;
      return rows
          .map((r) => ModerationComment.fromJson(r as Map<String, dynamic>))
          .toList();
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// "Approve" / "Restore" (visible) and "Hide" (hidden).
  Future<void> setCommentStatus(String commentId, CommentStatus status) async {
    try {
      await _client.rpc('admin_set_comment_status',
          params: {'p_comment_id': commentId, 'p_status': status.dbValue});
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  Future<void> approve(String commentId) => setCommentStatus(commentId, CommentStatus.visible);
  Future<void> hide(String commentId) => setCommentStatus(commentId, CommentStatus.hidden);
  Future<void> restore(String commentId) => setCommentStatus(commentId, CommentStatus.visible);

  /// "Reply as Campus Safety Team": visible immediately, staff badge,
  /// logged as staff_reply. Returns the new comment id.
  Future<String> replyAsStaff(
      {required String reportId, required String parentCommentId, required String text}) async {
    final problem = _validate(text);
    if (problem != null) throw RepositoryException(problem);
    try {
      final id = await _client.rpc('add_report_comment', params: {
        'p_report_id': reportId,
        'p_body': text.trim(),
        'p_parent_id': parentCommentId,
      });
      return id as String;
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// Permanently delete a comment (logged).
  Future<void> deleteComment(String commentId) async {
    try {
      await _client.rpc('delete_report_comment', params: {'p_comment_id': commentId});
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  // ---------------- Summary + audit trail ----------------

  /// Counts per Feed state and per comment state (summary cards).
  Future<ModerationCounts> fetchCounts() async {
    try {
      final rows = await _client.rpc('admin_moderation_counts') as List<dynamic>;
      final feed = {for (final s in FeedStatus.values) s: 0};
      final comments = {for (final s in CommentStatus.values) s: 0};
      for (final r in rows.cast<Map<String, dynamic>>()) {
        final total = (r['total'] as num).toInt();
        if (r['kind'] == 'feed') {
          feed[FeedStatus.fromDb(r['state'] as String)] = total;
        } else {
          comments[CommentStatus.fromDb(r['state'] as String)] = total;
        }
      }
      return ModerationCounts(feed: feed, comments: comments);
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// Latest moderation actions, optionally for one report.
  Future<List<ModerationLogEntry>> fetchLog({String? reportId, int limit = 50}) async {
    try {
      var query = _client.from('moderation_log').select(ModerationLogEntry.selectColumns);
      if (reportId != null) query = query.eq('report_id', reportId);
      final rows = await query.order('created_at', ascending: false).limit(limit);
      return rows.map(ModerationLogEntry.fromJson).toList();
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  static String? _validate(String text) {
    final t = text.trim();
    if (t.isEmpty) return 'Please write a reply.';
    if (t.length > ReportComment.maxLength) {
      return 'Replies can be at most ${ReportComment.maxLength} characters.';
    }
    return null;
  }
}
