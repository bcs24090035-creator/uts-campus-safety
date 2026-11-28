# Migration 0004 — Integration Guide for Members 1, 2, 3 and 5

**From:** Member 4
**Design:** [MIGRATION_0004_PROPOSAL.md](MIGRATION_0004_PROPOSAL.md) (decisions D1–D6)
**SQL:** `supabase/migrations/20261124000004_location_media_feed.sql`
**Tests:** `supabase/tests/rls_security_tests.sql` (19) + `supabase/tests/feed_media_security_tests.sql` (38)

> **The UI does not change.** Everything below is data wiring behind Member 2's existing screens.

---

## 1. Verification done before hand-over

| Check | Result |
|---|---|
| Migrations 0001 → 0004 on a local PostgreSQL with a Supabase stub (roles, `auth.uid()`, storage, realtime) | ✅ applies cleanly |
| Original RLS tests (updated to send `campus_area`) | ✅ 19/19 PASS, twice in a row |
| New 0004 tests | ✅ 38/38 PASS, twice in a row |
| Upgrade with existing data (3 old reports) | ✅ back-filled: `Not specified`, `CSR-2026-0001..0003`, statuses unchanged |
| Re-applying 0004 | ✅ safe, no duplicates |
| Storage cleanup rule (student deletes only own **unused** files; videos only into own folder) | ✅ |
| `flutter analyze` / `flutter test` (Member 4 repo) | ✅ no issues / 20 tests pass |
| On the shared Supabase project | ⏳ **not applied yet**. Member 4 applies it after the group has seen this guide. |
| Real file upload/download from a phone | ⏳ needs Member 3's form (checklist in §6) |

---

## 2. ⚠️ Two small code changes needed in the team branch

`IncidentReport.latitude` / `longitude` are now **`double?`**, because a report can have a text-only location (D2). The team branch `feature/m2-student-integration-20261120` reads them in exactly **two** places:

### 2a. `lib/features/reports/data/supabase_reports_adapter.dart` (lines 24–26)
```dart
// before
location:
    '${report.latitude.toStringAsFixed(5)}, '
    '${report.longitude.toStringAsFixed(5)}',
// after: Campus Area + Specific Location, e.g. "Library · Level 2"
location: report.locationLabel,
```
No UI change: the same `location` string field, just better text.

### 2b. `lib/admin/pages/report_detail_page.dart` (the restyled Web Admin)
Show `report.locationLabel` as the location, and only build the GPS text / map link when `report.hasCoordinates` is true. The Member 4 version of this page already does this and can be used as the reference.

Everything else in `lib/data/` is **added**, not changed.

---

## 3. Member 3 — Report an Issue

```dart
final repo = IncidentReportRepository();

final draft = NewIncidentReport(
  category: selectedCategory,                 // ReportCategory
  description: descriptionController.text,
  campusArea: selectedCampusArea,             // the dropdown value, as text (required)
  locationDetail: specificLocationController.text, // optional free text, saved as typed
  latitude: pickedLatLng?.latitude,           // optional: GPS or map
  longitude: pickedLatLng?.longitude,
  locationSource: usedMap ? LocationSource.map : LocationSource.gps, // ignored if no coordinates
);

final error = draft.validate();               // show in the form, before uploading
if (error != null) { /* show error */ return; }

final saved = await repo.createReportWithMedia(
  draft,
  photos: [ for (final f in pickedPhotos)     // up to 3
    MediaUpload(bytes: await f.readAsBytes(), extension: f.name.split('.').last) ],
  video: pickedVideo == null ? null :         // up to 1
    MediaUpload(bytes: await pickedVideo.readAsBytes(),
                extension: pickedVideo.name.split('.').last,
                durationSeconds: videoSeconds),
);
// saved.displayId -> e.g. "CSR-2026-0004" for the success screen
```
- Limits (same as the UI): photos 3 × 5 MB (JPG/PNG/WEBP), video 1 × 25 MB / 30 s (MP4/MOV/WEBM).
- If saving fails before the report exists, uploaded files are cleaned up automatically, so the user can simply retry.
- Don't send `reporter_id`, `status`, `report_code` or `feed_hidden`. The database sets them.

## 4. Member 2 — Dashboard, My Reports, Details, Feed, Comments

| UI | Call |
|---|---|
| Dashboard / My Reports | unchanged: `fetchMyReports()` via `SupabaseReportsAdapter` (after fix 2a) |
| Report ID text / search | `report.displayId` (`CSR-2026-0001`) |
| Details: photos + video | `repo.fetchAttachments(report.id)` → `repo.attachmentUrl(a)` (signed URL, 1 h) |
| Campus Feed list | `FeedRepository().fetchFeed(category: ..., limit: 20, offset: 0)` → `List<FeedItem>` (`title`, `locationLabel`, `description`, `status`, `createdAt`, `noticedCount`, `noticedByMe`, `commentCount`, `isMine`) |
| Feed → View details | `FeedRepository().fetchFeedItem(id)` (null = hidden/removed) |
| "I also noticed" | `FeedRepository().setNoticed(id, true/false)` |
| Comments list | `CommentRepository().fetchComments(reportId)` → `authorLabel`, `isStaff`, `isMine`, `helpfulCount`, `helpfulByMe` |
| Add / delete comment | `addComment(reportId, text)` / `deleteComment(id)`. `CommentRepository.validate(text)` matches the 500-char field. |
| Helpful | `setHelpful(commentId, true/false)` (own comments are rejected, as in the UI) |

Feed entries never include the reporter, exact GPS or media (D3/D4). In Feed details, show media only for `isMine` reports.

## 5. Member 5 — Notifications + offline cache

| Need | Call |
|---|---|
| Notifications page | `NotificationRepository().fetchMine()` → `AppNotification` (`title`, `message`, `kind`, `reportId`, `isRead`, `createdAt`). `kind` maps 1:1 to `CampusNotificationKind`. |
| Mark read / Mark all as read | `markRead(id)` / `markAllRead()` |
| Phone pop-up | `NotificationRepository().watchMine()` (Realtime stream). Show a local notification for new unread items. |
| Offline cache | `IncidentReport.toJson()/fromJson()`, `FeedItem.toJson()/fromJson()`, `AppNotification.toJson()/fromJson()`. Old cached reports without the new fields still load. |

Notifications are created **by the database** when a report is submitted (`received`) or an admin changes the status (`in_progress`, `resolved`). The app cannot create them.

## 6. Member 1 — Auth

No change needed. Comment authors are anonymous ("Student" / "You" / "Campus Safety Team"), so no display name is required at registration.

---

## 7. After applying on the shared project: device checklist

1. Run both SQL test files in the SQL Editor → all PASS (screenshot).
2. Student A submits: 3 photos + 1 video + Campus Area + Specific Location, no GPS → success screen shows `CSR-…`.
3. Student A: My Reports shows it; Details shows 3 photos + video.
4. Student B: Feed shows it **without** photos/GPS; B comments + "I also noticed" + Helpful on A's comment.
5. Student A sees B's comment as "Student", own comments as "You"; cannot Helpful own comment.
6. Admin (Web Admin): sees all media; changes status → Student A gets a "Report in progress" notification.
7. Try a 4th photo / 30 MB video / PDF → rejected with a clear message.
