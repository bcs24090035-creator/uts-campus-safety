import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uts_campus_safety/admin/widgets/status_chip.dart';
import 'package:uts_campus_safety/data/models/app_notification.dart';
import 'package:uts_campus_safety/data/models/feed_item.dart';
import 'package:uts_campus_safety/data/models/incident_report.dart';
import 'package:uts_campus_safety/data/models/moderation_log_entry.dart';
import 'package:uts_campus_safety/data/models/report_attachment.dart';
import 'package:uts_campus_safety/data/models/report_category.dart';
import 'package:uts_campus_safety/data/models/report_comment.dart';
import 'package:uts_campus_safety/data/models/report_status.dart';
import 'package:uts_campus_safety/data/models/user_role.dart';
import 'package:uts_campus_safety/data/repositories/comment_repository.dart';

Map<String, dynamic> sampleRow() => {
      'id': '11111111-1111-4111-8111-111111111111',
      'reporter_id': '22222222-2222-4222-8222-222222222222',
      'category': 'lighting',
      'description': 'Street light broken near library',
      'latitude': 1.5,
      'longitude': 111, // int from JSON must still become double
      'photo_path': '22222222-2222-4222-8222-222222222222/a.jpg',
      'status': 'in_progress',
      'created_at': '2026-11-13T01:02:03.000Z',
      'updated_at': '2026-11-13T04:05:06+00:00',
    };

void main() {
  group('ReportStatus (must match DB CHECK constraint)', () {
    test('db values are exactly pending / in_progress / resolved', () {
      expect(ReportStatus.values.map((s) => s.dbValue),
          ['pending', 'in_progress', 'resolved']);
    });
    test('workflow order', () {
      expect(ReportStatus.pending.next, ReportStatus.inProgress);
      expect(ReportStatus.inProgress.next, ReportStatus.resolved);
      expect(ReportStatus.resolved.next, isNull);
    });
    test('unknown value throws', () {
      expect(() => ReportStatus.fromDb('done'), throwsFormatException);
    });
  });

  group('ReportCategory / UserRole', () {
    test('categories match migration 0001', () {
      expect(ReportCategory.values.map((c) => c.dbValue), [
        'safety_hazard',
        'facility_damage',
        'suspicious_activity',
        'lighting',
        'other',
      ]);
    });
    test('roles', () {
      expect(UserRole.fromDb('admin'), UserRole.admin);
      expect(() => UserRole.fromDb('superuser'), throwsFormatException);
    });
  });

  group('IncidentReport JSON', () {
    test('fromJson parses a REST API row', () {
      final r = IncidentReport.fromJson(sampleRow());
      expect(r.category, ReportCategory.lighting);
      expect(r.status, ReportStatus.inProgress);
      expect(r.longitude, 111.0);
      expect(r.createdAt.isUtc, isTrue);
    });
    test('toJson -> fromJson round trip (for offline cache)', () {
      final r = IncidentReport.fromJson(sampleRow());
      final again = IncidentReport.fromJson(r.toJson());
      expect(again.toJson(), r.toJson());
    });
  });

  group('IncidentReport after migration 0004', () {
    test('old cached row without new fields still parses', () {
      final r = IncidentReport.fromJson(sampleRow());
      expect(r.reportCode, isNull);
      expect(r.campusArea, isNull);
      expect(r.locationSource, LocationSource.none);
      expect(r.feedHidden, isFalse);
      expect(r.feedStatus, FeedStatus.awaitingReview);
      expect(r.locationLabel, 'Location not specified');
      expect(r.displayId, '11111111');
    });
    test('text-only report: no coordinates, label from text', () {
      final r = IncidentReport.fromJson({
        ...sampleRow(),
        'latitude': null,
        'longitude': null,
        'report_code': 'CSR-2026-0007',
        'campus_area': 'Library',
        'location_detail': 'Level 2, near lift',
        'location_source': 'none',
      });
      expect(r.hasCoordinates, isFalse);
      expect(r.locationLabel, 'Library · Level 2, near lift');
      expect(r.displayId, 'CSR-2026-0007');
      expect(IncidentReport.fromJson(r.toJson()).toJson(), r.toJson());
    });
  });

  group('NewIncidentReport', () {
    NewIncidentReport make({
      String d = 'Wet floor at lobby',
      String area = 'Block A',
      double? lat = 1.5,
      double? lng = 110.3,
      LocationSource? source,
      String? detail,
    }) =>
        NewIncidentReport(
          category: ReportCategory.safetyHazard,
          description: d,
          campusArea: area,
          locationDetail: detail,
          latitude: lat,
          longitude: lng,
          locationSource: source,
        );

    test('insert body never contains reporter_id, status or report_code', () {
      final body = make().toInsertJson();
      expect(body.containsKey('reporter_id'), isFalse);
      expect(body.containsKey('status'), isFalse);
      expect(body.containsKey('report_code'), isFalse);
      expect(body.containsKey('feed_hidden'), isFalse);
      expect(body.containsKey('feed_status'), isFalse);
      expect(body.containsKey('photo_path'), isFalse);
      expect(body['category'], 'safety_hazard');
      expect(body['campus_area'], 'Block A');
      expect(body['location_source'], 'gps');
    });
    test('text-only location sends no coordinates and source none', () {
      final body = make(lat: null, lng: null, detail: '  Room B2-05 ').toInsertJson();
      expect(body.containsKey('latitude'), isFalse);
      expect(body.containsKey('longitude'), isFalse);
      expect(body['location_source'], 'none');
      expect(body['location_detail'], 'Room B2-05');
    });
    test('map pick keeps source map', () {
      expect(make(source: LocationSource.map).toInsertJson()['location_source'], 'map');
    });
    test('validation mirrors DB constraints', () {
      expect(make().validate(), isNull);
      expect(make(lat: null, lng: null).validate(), isNull);
      expect(make(d: ' abc ').validate(), isNotNull);
      expect(make(d: 'x' * 1001).validate(), isNotNull);
      expect(make(lat: 91).validate(), isNotNull);
      expect(make(area: '   ').validate(), isNotNull);
      expect(make(area: 'x' * 81).validate(), isNotNull);
      expect(make(detail: 'x' * 121).validate(), isNotNull);
      expect(make(lng: null).validate(), isNotNull); // half coordinates
      expect(make(lat: null, lng: null, source: LocationSource.gps).validate(), isNotNull);
      expect(make(source: LocationSource.none).validate(), isNotNull);
    });
  });

  group('New 0004 models', () {
    test('FeedItem parses get_campus_feed rows', () {
      final f = FeedItem.fromJson({
        'id': 'r1',
        'report_code': 'CSR-2026-0002',
        'category': 'facility_damage',
        'campus_area': 'Library',
        'location_detail': null,
        'description': 'Leaking pipe',
        'status': 'pending',
        'created_at': '2026-11-24T01:00:00Z',
        'noticed_count': 3,
        'noticed_by_me': true,
        'comment_count': 2,
        'is_mine': false,
      });
      expect(f.title, 'Facility Damage');
      expect(f.locationLabel, 'Library');
      expect(f.noticedCount, 3);
      expect(FeedItem.fromJson(f.toJson()).toJson(), f.toJson());
    });
    test('ReportComment parses get_report_comments rows', () {
      final c = ReportComment.fromJson({
        'id': 'c1',
        'body': 'Maintenance informed.',
        'created_at': '2026-11-24T02:00:00Z',
        'author_label': 'Campus Safety Team',
        'is_staff': true,
        'is_mine': false,
        'helpful_count': 1,
        'helpful_by_me': false,
      });
      expect(c.isStaff, isTrue);
      expect(CommentRepository.validate('   '), isNotNull);
      expect(CommentRepository.validate('x' * 501), isNotNull);
      expect(CommentRepository.validate('Seen it too'), isNull);
    });
    test('AppNotification kinds match the Notifications UI', () {
      expect(NotificationKind.values.map((k) => k.dbValue),
          ['received', 'in_progress', 'resolved']);
      final n = AppNotification.fromJson({
        'id': 'n1',
        'report_id': 'r1',
        'kind': 'in_progress',
        'title': 'Report in progress',
        'message': 'Your Lighting report (CSR-2026-0001) is now marked as In Progress.',
        'is_read': false,
        'created_at': '2026-11-24T03:00:00Z',
      });
      expect(n.kind, NotificationKind.inProgress);
    });
    test('ReportAttachment buckets and limits match migration 0004', () {
      expect(AttachmentKind.photo.bucket, 'report-photos');
      expect(AttachmentKind.video.bucket, 'report-videos');
      expect(MediaLimits.maxPhotos, 3);
      expect(MediaLimits.maxPhotoBytes, 5242880);
      expect(MediaLimits.maxVideoBytes, 26214400);
    });
  });

  group('Migration 0005 models', () {
    test('Feed / comment states match Web Admin v2.3 and the SQL checks', () {
      expect(FeedStatus.values.map((s) => s.dbValue),
          ['awaiting_review', 'published', 'hidden']);
      expect(CommentStatus.values.map((s) => s.dbValue),
          ['needs_review', 'visible', 'hidden']);
    });
    test('data cached with the 0004 feed_hidden flag still loads', () {
      final r = IncidentReport.fromJson({...sampleRow(), 'feed_hidden': true});
      expect(r.feedStatus, FeedStatus.hidden);
      expect(IncidentReport.fromJson(r.toJson()).feedStatus, FeedStatus.hidden);
    });
    test('reply fields parse', () {
      final c = ReportComment.fromJson({
        'id': 'c3', 'body': 'Maintenance will replace it today.',
        'created_at': '2026-11-28T02:00:00Z', 'author_label': 'Campus Safety Team',
        'is_staff': true, 'is_mine': false, 'helpful_count': 0, 'helpful_by_me': false,
        'parent_id': 'c1', 'reply_to': 'You', 'status': 'visible',
      });
      expect(c.isReply, isTrue);
      expect(c.replyTo, 'You');
      expect(c.status, CommentStatus.visible);
    });
    test('audit log summary text', () {
      final e = ModerationLogEntry.fromJson({
        'id': 'l1', 'actor_id': 'a', 'action': 'feed_status', 'target_type': 'report',
        'target_id': 'r1', 'report_id': 'r1', 'from_value': 'awaiting_review',
        'to_value': 'published', 'created_at': '2026-11-28T03:00:00Z',
      });
      expect(e.summary, 'Feed: awaiting_review → published');
    });
  });

  group('Dart models match the SQL functions in migrations 0004/0005', () {
    final sql = File('supabase/migrations/20261124000004_location_media_feed.sql')
            .readAsStringSync() +
        File('supabase/migrations/20261128000005_moderation_review.sql')
            .readAsStringSync();

    // Column names listed in "returns table ( ... )" of a function
    // (the LAST definition wins, as when the migrations are applied in order).
    List<String> returnedColumns(String fn) {
      final start = RegExp('create (or replace )?function public\\.$fn\\(')
          .allMatches(sql)
          .last
          .start;
      final block = sql.substring(start);
      final body = block.substring(
          block.indexOf('returns table (') + 'returns table ('.length,
          block.indexOf(')\nlanguage'));
      return RegExp(r'^\s*([a-z_]+)\s', multiLine: true)
          .allMatches(body)
          .map((m) => m.group(1)!)
          .toList();
    }

    test('get_campus_feed / get_feed_item == FeedItem fields', () {
      final dartKeys = FeedItem.fromJson({
        'id': 'r', 'report_code': 'c', 'category': 'other', 'campus_area': 'a',
        'location_detail': null, 'description': 'd', 'status': 'pending',
        'created_at': '2026-11-24T00:00:00Z', 'noticed_count': 0,
        'noticed_by_me': false, 'comment_count': 0, 'is_mine': false,
      }).toJson().keys.toList();
      expect(returnedColumns('get_campus_feed'), dartKeys);
      expect(returnedColumns('get_feed_item'), dartKeys);
    });
    test('get_report_comments == ReportComment fields', () {
      expect(returnedColumns('get_report_comments'), [
        'id', 'body', 'created_at', 'author_label', 'is_staff', 'is_mine',
        'helpful_count', 'helpful_by_me', 'parent_id', 'reply_to', 'status',
      ]);
    });
    test('admin_list_comments == ModerationComment fields', () {
      final m = ModerationComment.fromJson({
        'id': 'c', 'report_id': 'r', 'report_code': 'CSR-2026-0001', 'category': 'other',
        'body': 'b', 'created_at': '2026-11-28T00:00:00Z', 'status': 'needs_review',
        'is_staff': false, 'author_label': 'Student', 'author_email': 's@x',
        'helpful_count': 0, 'parent_id': null, 'reply_to': null,
      });
      expect(m.status, CommentStatus.needsReview);
      expect(returnedColumns('admin_list_comments'), [
        'id', 'report_id', 'report_code', 'category', 'body', 'created_at', 'status',
        'is_staff', 'author_label', 'author_email', 'helpful_count', 'parent_id', 'reply_to',
      ]);
    });
    test('moderation_log columns == ModerationLogEntry.selectColumns', () {
      final table = sql.substring(sql.indexOf('create table if not exists public.moderation_log'));
      final body = table.substring(table.indexOf('(') + 1, table.indexOf('\n);'));
      final cols = RegExp(r'^\s*([a-z_]+)\s', multiLine: true)
          .allMatches(body).map((m) => m.group(1)!).toList();
      expect(ModerationLogEntry.selectColumns.split(', '), cols);
    });
  });

  testWidgets('StatusChip shows the label', (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: StatusChip(ReportStatus.inProgress))));
    expect(find.text('In Progress'), findsOneWidget);
  });
}
