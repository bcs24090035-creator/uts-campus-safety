import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uts_campus_safety/admin/widgets/status_chip.dart';
import 'package:uts_campus_safety/data/models/incident_report.dart';
import 'package:uts_campus_safety/data/models/report_category.dart';
import 'package:uts_campus_safety/data/models/report_status.dart';
import 'package:uts_campus_safety/data/models/user_role.dart';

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

  group('NewIncidentReport', () {
    NewIncidentReport make({String d = 'Wet floor at lobby', double lat = 1.5}) =>
        NewIncidentReport(
            category: ReportCategory.safetyHazard,
            description: d,
            latitude: lat,
            longitude: 110.3);

    test('insert body never contains reporter_id or status', () {
      final body = make().toInsertJson();
      expect(body.containsKey('reporter_id'), isFalse);
      expect(body.containsKey('status'), isFalse);
      expect(body.containsKey('photo_path'), isFalse);
      expect(body['category'], 'safety_hazard');
    });
    test('validation mirrors DB constraints', () {
      expect(make().validate(), isNull);
      expect(make(d: ' abc ').validate(), isNotNull);
      expect(make(d: 'x' * 1001).validate(), isNotNull);
      expect(make(lat: 91).validate(), isNotNull);
    });
  });

  testWidgets('StatusChip shows the label', (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: StatusChip(ReportStatus.inProgress))));
    expect(find.text('In Progress'), findsOneWidget);
  });
}
