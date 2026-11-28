import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/feed_item.dart';
import '../models/report_category.dart';
import 'repository_exception.dart';

/// Campus Feed (migration 0004). Reads go through database functions that
/// return only anonymised fields: no reporter, GPS or media (D3/D4).
class FeedRepository {
  FeedRepository([SupabaseClient? client])
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  /// Newest first. [category] filters by one category (Feed filter chips).
  /// Hidden reports are not included. Max 50 per page.
  Future<List<FeedItem>> fetchFeed({
    ReportCategory? category,
    int limit = 20,
    int offset = 0,
  }) async {
    try {
      final rows = await _client.rpc('get_campus_feed', params: {
        'p_category': category?.dbValue,
        'p_limit': limit,
        'p_offset': offset,
      }) as List<dynamic>;
      return rows
          .map((r) => FeedItem.fromJson(r as Map<String, dynamic>))
          .toList();
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// One Feed entry ("View details"). Returns null when the report is
  /// hidden or doesn't exist.
  Future<FeedItem?> fetchFeedItem(String reportId) async {
    try {
      final rows = await _client.rpc('get_feed_item',
          params: {'p_report_id': reportId}) as List<dynamic>;
      if (rows.isEmpty) return null;
      return FeedItem.fromJson(rows.first as Map<String, dynamic>);
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }

  /// "I also noticed" on/off. Safe to call repeatedly: it never double-counts.
  Future<void> setNoticed(String reportId, bool noticed) async {
    try {
      await _client.rpc('set_report_noticed',
          params: {'p_report_id': reportId, 'p_noticed': noticed});
    } catch (e) {
      throw RepositoryException.from(e);
    }
  }
}
