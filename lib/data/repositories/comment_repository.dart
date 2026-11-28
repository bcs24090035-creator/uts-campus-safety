import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/report_comment.dart';
import 'repository_exception.dart';

/// Comments and "Helpful" reactions (migration 0004). All calls go through
/// database functions, which enforce who may read, add and delete.
class CommentRepository {
  CommentRepository([SupabaseClient? client])
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  /// Oldest first, with author label ("You" / "Student" /
  /// "Campus Safety Team"), staff flag and Helpful totals.
  Future<List<ReportComment>> fetchComments(String reportId) async {
    try {
      final rows = await _client.rpc('get_report_comments',
          params: {'p_report_id': reportId}) as List<dynamic>;
      return rows
          .map((r) => ReportComment.fromJson(r as Map<String, dynamic>))
          .toList();
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// Same rule as the database (1-500 characters after trimming).
  /// Returns null if valid.
  static String? validate(String text) {
    final t = text.trim();
    if (t.isEmpty) return 'Please write a comment.';
    if (t.length > ReportComment.maxLength) {
      return 'Comments can be at most ${ReportComment.maxLength} characters.';
    }
    return null;
  }

  /// Adds a comment (or a reply when [parentId] is given) and returns its id.
  /// Student comments start as "needs review" but are shown immediately (D7).
  Future<String> addComment(String reportId, String text, {String? parentId}) async {
    final problem = validate(text);
    if (problem != null) throw RepositoryException(problem);
    try {
      final id = await _client.rpc('add_report_comment', params: {
        'p_report_id': reportId,
        'p_body': text.trim(),
        'p_parent_id': ?parentId,
      });
      return id as String;
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// Deletes your own comment (admins can delete any comment).
  Future<void> deleteComment(String commentId) async {
    try {
      await _client.rpc('delete_report_comment',
          params: {'p_comment_id': commentId});
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// "Helpful" on/off. Not allowed on your own comment. Never double-counts.
  Future<void> setHelpful(String commentId, bool helpful) async {
    try {
      await _client.rpc('set_comment_helpful',
          params: {'p_comment_id': commentId, 'p_helpful': helpful});
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }
}
