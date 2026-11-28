import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/app_notification.dart';
import 'repository_exception.dart';

/// Notifications (migration 0004). The database creates them automatically
/// when a report is submitted or its status changes. The app reads them and
/// marks them as read. Member 5 can use [watchMine] to show a local phone
/// notification when a new one arrives.
class NotificationRepository {
  NotificationRepository([SupabaseClient? client])
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;
  static const String _table = 'notifications';

  /// Newest first.
  Future<List<AppNotification>> fetchMine({bool unreadOnly = false, int limit = 50}) async {
    try {
      var query = _client.from(_table).select(AppNotification.selectColumns);
      if (unreadOnly) query = query.eq('is_read', false);
      final rows = await query.order('created_at', ascending: false).limit(limit);
      return rows.map(AppNotification.fromJson).toList();
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  Future<void> markRead(String notificationId) async {
    try {
      await _client.from(_table).update({'is_read': true}).eq('id', notificationId);
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// "Mark all as read".
  Future<void> markAllRead() async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) throw const RepositoryException('Please log in first.');
    try {
      await _client
          .from(_table)
          .update({'is_read': true})
          .eq('user_id', uid)
          .eq('is_read', false);
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// Live list of the current user's notifications (Supabase Realtime),
  /// newest first. Emits again whenever one is added or marked read.
  Stream<List<AppNotification>> watchMine() {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) {
      return Stream.error(const RepositoryException('Please log in first.'));
    }
    return _client
        .from(_table)
        .stream(primaryKey: ['id'])
        .eq('user_id', uid)
        .order('created_at', ascending: false)
        .map((rows) => rows.map(AppNotification.fromJson).toList());
  }
}
