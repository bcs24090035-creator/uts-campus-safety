# Migration 0004 Proposal — Location, Media, Campus Feed, Comments & Reactions

**Owner:** Member 4 (Supabase + REST API + Web Admin)
**Status:** D1–D6 decided by Member 4 on 24 Nov 2026 (see §1). SQL is written in `supabase/migrations/20261124000004_location_media_feed.sql`. **It has not been applied yet.**
**Based on:** Student UI in `feature/m2-student-integration-20261120` (Member 2) and the lecturer's suggested enhancements (Campus Feed, Comments, Reactions, Video Upload).

---

## 0. Ground rules for this change

1. **The UI stays as Member 2 designed it.** The database is shaped to fit the existing screens. No screen, field, button or label needs to change.
2. **Nothing that works today breaks.** Existing tables, columns, the 19 RLS tests, the Web Admin and `IncidentReportRepository` keep working. Everything here is *added*.
3. **Security stays in the database.** Every rule below is enforced by RLS or database functions, not just by the app.
4. This is a change to the shared schema, so it needs **group approval** (Project Specification §6). It's also a real **Change Request** for the ITPM Monitoring & Controlling records.

---

## 1. Decisions

✅ **All six were decided on 24 Nov 2026 as recommended below.** D1/D2 follow Member 4's preference: text location, optional coordinates.

> **Update 28 Nov 2026 (migration 0005):** to match Web Admin v2.3, the `feed_hidden` flag (D3) became `feed_status` = awaiting_review / published / hidden. Comments gained moderation states, staff replies and an audit trail (D7–D9). See [INTEGRATION_0005.md](INTEGRATION_0005.md).

| # | Question | Recommendation | Why |
|---|---|---|---|
| **D1** | How is the location stored? | **As text, exactly what the student chose/typed.** The database saves the selected **Campus Area** text and the optional **Specific Location** text. It does **not** keep its own list of areas. The dropdown's options stay in the UI and are owned by Member 2. *(Member 4's preference)* | Simplest option, and the UI stays exactly as it is. Changing the dropdown options later only needs a UI change, never a migration. |
| **D2** | A student gives only text (no GPS / map point). What coordinates are saved? | **None.** `latitude`/`longitude` become **optional**: both are saved when GPS or a map point exists, otherwise both are left empty. The text location is always present. | Without an area table there's no centre point to fall back on, and saving fake coordinates would mislead admins. |
| **D3** | Which reports appear in the **Campus Feed**? | **All reports appear in the Feed, anonymised.** Admins can hide a report from the Feed (e.g. sensitive *suspicious_activity* reports). | Needs no new student UI (no "make public" switch exists in the form). |
| **D4** | What does the Feed show for other students' reports? | Category, Campus Area, Specific Location, description, status, date. **Never** the reporter's identity or exact GPS coordinates. Photos/videos stay **private** (owner + admin only) in this phase. | Protects reporters' privacy; media may show people's faces. |
| **D5** | What name is shown on comments? (Register only asks for email + password.) | Students show as **"Student"**, own comments as **"You"**, admins as **"Campus Safety Team"** with the staff badge. | No name field exists in the UI, and email addresses shouldn't be public. |
| **D6** | Media limits | Photos: **max 3**, JPG/PNG/WEBP, **5 MB** each. Video: **max 1**, MP4/MOV/WEBM, **25 MB**, **30 s**. | Matches the limits already shown in the UI. Supabase Free plan allows up to 50 MB per file and 1 GB total, so 25 MB is safe. |

> D3 changes our original rule *"students can only see their own reports"*. That rule still holds for the **full** report (exact location, photos, reporter). The Feed only exposes an anonymised summary.

---

## 1b. Every UI field → where it is stored

Checked against Member 2's branch `feature/m2-student-integration-20261120`. ✅ = already in the database today, 🆕 = added by this proposal.

| Screen | UI field | Database | |
|---|---|---|---|
| Report an Issue | Category | `incident_reports.category` | ✅ |
| | Description (5–1000 chars) | `incident_reports.description` | ✅ |
| | Campus Area (dropdown, required) | `incident_reports.campus_area`, the chosen text as-is | 🆕 |
| | Specific Location (free text, optional) | `incident_reports.location_detail`, exactly as typed | 🆕 |
| | Use GPS / Choose on map (optional) | `latitude`, `longitude` (now optional) + `location_source` | ✅ / 🆕 |
| | Up to 3 photos | `report_attachments` (kind = photo) + `report-photos` bucket | 🆕 |
| | 1 video (≤ 25 MB, ≤ 30 s) | `report_attachments` (kind = video) + `report-videos` bucket | 🆕 |
| Dashboard / My Reports | Status counts, recent reports | `incident_reports` (own rows) | ✅ |
| | Report ID shown + "Search by report ID" | `incident_reports.report_code` (e.g. `CSR-2026-0001`) | 🆕 |
| | Status (Pending / In Progress / Resolved) | `incident_reports.status` | ✅ |
| Report Details | Date submitted | `incident_reports.created_at` | ✅ |
| | Location | `campus_area` + `location_detail` (+ coordinates if any) | 🆕 |
| | Attached Photos (+ video) | `report_attachments` → signed URLs | 🆕 |
| | Status timeline | `incident_reports.status` (timeline shows current status only) | ✅ |
| Campus Feed | Title, category, location, description, status, date | `get_campus_feed()`: anonymised fields only | 🆕 |
| | "I also noticed" | `report_noticed` | 🆕 |
| | Comment count | `get_campus_feed()` | 🆕 |
| Comments sheet | Author ("Student" / "You" / staff), message, time | `report_comments` + `get_report_comments()` | 🆕 |
| | Staff badge | derived from `profiles.role = 'admin'` | 🆕 |
| | Helpful (not on own comment) | `comment_helpful` | 🆕 |
| | Delete own comment | `report_comments` delete policy | 🆕 |
| Notifications | Title, message, date, kind, related report | `notifications` (created by the database) | 🆕 |
| | Read / Mark all as read | `notifications.is_read` | 🆕 |
| Login / Register | Email, password | Supabase Auth (`auth.users`) + `profiles` (auto-created, role = student) | ✅ |
| Profile | Account email, Sign out | Supabase Auth session | ✅ |
| Settings | Dark mode, preferences | stored on the phone only (`shared_preferences`), no database needed | — |

---

## 2. Schema changes

### 2.1 No area table (D1)
There is **no `campus_areas` table**. The Campus Area dropdown keeps its own list in the UI, and the database stores the chosen text as-is.

### 2.2 Changes to `incident_reports`
| Column | Change | Notes |
|---|---|---|
| `campus_area` | **new**, text, max 80 chars | the form's required "Campus Area" value, stored as text. **Required for new reports.** Nullable at the database level only so the 3 existing test reports stay valid. |
| `location_detail` | **new**, text, nullable, max 120 chars | the form's optional "Specific Location", exactly as typed |
| `location_source` | **new**, text: `gps` / `map` / `none` | how the coordinates were obtained (D2) |
| `latitude`, `longitude` | **changed**: required → **optional** | either **both** set (GPS or map) or **both** empty (text only). A check constraint prevents only one being set. Existing range checks stay. |
| `feed_hidden` | **new**, boolean, default false | admin can remove a report from the Feed (D3) |
| `report_code` | **new**, text, unique, set by the database | the human-friendly **Report ID** the UI shows and searches, e.g. `CSR-2026-0001` (year + running number). Students can't set or change it. Existing reports get codes too. |

`photo_path` is **kept** for compatibility. For new reports it holds the **first photo**, so the current Web Admin and Dashboard keep showing a photo with no code changes.

### 2.3 New table: `report_attachments` (D6)
| Column | Type | Notes |
|---|---|---|
| `id` | uuid, PK | |
| `report_id` | uuid → `incident_reports.id`, cascade | |
| `owner_id` | uuid, default `auth.uid()` | |
| `kind` | `photo` / `video` | |
| `storage_path` | text | must start with `<owner_id>/` |
| `mime_type`, `size_bytes`, `duration_seconds` | | checked against D6 limits |
| `position` | smallint 0–2 | photo order (the UI shows up to 3 thumbnails) |
| `created_at` | timestamptz | |

A database trigger enforces **max 3 photos and 1 video per report**.

### 2.4 New table: `report_comments`
| Column | Type | Notes |
|---|---|---|
| `id` | uuid, PK | |
| `report_id` | uuid → `incident_reports.id`, cascade | |
| `author_id` | uuid, default `auth.uid()` | |
| `body` | text, 1–500 chars | the UI's `maxLength: 500` |
| `created_at` | timestamptz | server time (fixes the demo's device-clock timestamps) |

### 2.5 New tables: reactions
| Table | Key | Meaning in the UI |
|---|---|---|
| `report_noticed` | (`report_id`, `user_id`) | **"I also noticed"** on a Feed card, once per student per report |
| `comment_helpful` | (`comment_id`, `user_id`) | **"Helpful"** on a comment, once per student per comment; **not allowed on your own comment** (the UI already prevents this, and the database will too) |

The primary keys make double-taps and retries harmless: a duplicate reaction is impossible.

### 2.6 New table: `notifications`
Matches the fields of the Notifications screen (`CampusNotificationRecord`).

| Column | Type | UI field |
|---|---|---|
| `id` | uuid, PK | `id` |
| `user_id` | uuid → `profiles.id` | (whose notification) |
| `report_id` | uuid → `incident_reports.id`, cascade | `reportId` |
| `kind` | `received` / `in_progress` / `resolved` | `kind` (`received`, `inProgress`, `resolved`) |
| `title`, `message` | text | `title`, `message`, e.g. "Report in progress" / "The wet floor report is now marked as In Progress." |
| `is_read` | boolean, default false | `isRead`, "Mark all as read" |
| `created_at` | timestamptz | `dateLabel` |

Rows are **created by the database itself**:
- when a student submits a report → `received`
- when an admin changes the status → `in_progress` / `resolved`

Students can't create fake notifications. They can only read their own and mark them as read. Member 5 can watch this table to trigger the phone's **local notifications**.

### 2.7 Storage
| Bucket | Status | Limits |
|---|---|---|
| `report-photos` | exists (private) | unchanged: 5 MB, JPG/PNG/WEBP |
| `report-videos` | **new**, private | 25 MB, `video/mp4`, `video/quicktime`, `video/webm` |

Same folder rule as photos: `<user-id>/<file>`. **New:** a student may delete their **own** file only while **no report uses it**, which cleans up uploads that succeeded when report creation then failed.

---

## 3. Who can do what

| Action | Logged out | Student | Admin |
|---|---|---|---|
| Read **full** report (exact GPS, media, reporter) | ✗ | own only | all |
| Read **Feed summary** of other students' reports | ✗ | ✓ (not hidden ones) | ✓ (all) |
| Create report + up to 3 photos + 1 video | ✗ | own | — |
| See photos/videos | ✗ | own reports only | all |
| Hide/unhide a report from the Feed | ✗ | ✗ | ✓ |
| Read comments | ✗ | on reports they can see | all |
| Add a comment | ✗ | ✓ | ✓ (shown as staff) |
| Delete a comment | ✗ | own only | any |
| Edit a comment | ✗ | ✗ | ✗ |
| "I also noticed" / "Helpful" | ✗ | add/remove own | add/remove own |
| See who reacted | ✗ | ✗ (only counts + "did I react") | ✗ (only counts) |
| Read notifications | ✗ | own only | own only |
| Mark notification as read | ✗ | own only | own only |
| Create notifications | ✗ | ✗ (database creates them) | ✗ (database creates them) |
| Set / change Report ID (`report_code`) | ✗ | ✗ | ✗ (database creates it) |
| Change report status | ✗ | ✗ | ✓ (unchanged) |

---

## 4. App-facing API (what each screen calls)

Members keep using the shared repository pattern: no hand-written Supabase queries in UI code.

| Screen (Member 2 UI) | Owner wiring it | New repository method | Backend |
|---|---|---|---|
| Report an Issue: submit | Member 3 | `IncidentReportRepository.createReportWithMedia(draft, photos, video)`. `draft` now also carries `campusArea`, optional `locationDetail`, optional `latitude`/`longitude` and `locationSource`. | uploads files → inserts report + attachments |
| Report Details: attached photos/video | Member 2 | `IncidentReportRepository.fetchAttachments(reportId)` + signed URLs | `report_attachments` + private buckets |
| Campus Feed list | Member 2 | `FeedRepository.fetchFeed(category:, limit:, offset:)` | `get_campus_feed()` function (anonymised fields + counts + "noticed by me" + "is mine") |
| Feed → View details | Member 2 | `FeedRepository.fetchFeedItem(id)` | `get_feed_item()` function |
| "I also noticed" | Member 2 | `FeedRepository.setNoticed(reportId, bool)` | `report_noticed` |
| Comments sheet: list | Member 2 | `CommentRepository.fetchComments(reportId)` | `get_report_comments()` (author label "Student"/"You"/"Campus Safety Team", staff flag, Helpful count, "helpful by me") |
| Comments sheet: add / delete | Member 2 | `CommentRepository.add(reportId, text)` / `delete(id)` | `report_comments` |
| "Helpful" | Member 2 | `CommentRepository.setHelpful(commentId, bool)` | `comment_helpful` |
| My Reports: "Search by report ID" | Member 2 | existing `fetchMyReports()`, which now also returns `reportCode` | `report_code` column |
| Notifications page: list / Mark all as read | Member 5 (with Member 2's UI) | `NotificationRepository.fetchMine()`, `markRead(id)`, `markAllRead()` | `notifications` |
| Phone pop-up (local notification) | Member 5 | `NotificationRepository.watchNew()` (Supabase Realtime) | `notifications` |
| Web Admin: hide from Feed, delete comment | Member 4 | `AdminRepository.setFeedHidden()` / `deleteComment()` | *Optional phase 2. Needs a small Web Admin control, to be agreed with Member 2 first.* |

Feed reads go through **database functions** rather than direct table reads. That way other students can only ever receive the anonymised columns, never `reporter_id` or exact coordinates.

---

## 5. Compatibility

| Existing piece | Impact |
|---|---|
| `incident_reports` columns, statuses, categories | unchanged |
| `IncidentReport` model / `fromJson` | New fields are added as **optional** properties. ⚠️ `latitude`/`longitude` become `double?` (optional), so code that reads them must handle "no coordinates". |
| `SupabaseReportsAdapter` (Member 2) | ⚠️ one small code change (not a UI change): its location text should use Campus Area + Specific Location, and only show coordinates when they exist. Member 4 can prepare this change for Member 2 to review. |
| Web Admin (list, details, status update) | still works. `photo_path` still holds the first photo. Details shows the text location and hides the map link when there are no coordinates (Member 4 updates this). |
| 19 existing RLS tests | must all still pass. New tests are added for every row in §3. |
| Offline cache (Member 5) | `toJson()`/`fromJson()` stay compatible. New optional fields are ignored by old cached rows. |

---

## 6. Test plan (run before handing over)

- All **19 existing** RLS tests still PASS.
- New SQL tests for every ✓/✗ in §3, for example:
  - student A cannot see student B's GPS, reporter id or media through the Feed
  - hidden reports don't appear in another student's Feed
  - a 4th photo or a 2nd video is rejected
  - a new report without Campus Area is rejected; a report with only one of latitude/longitude is rejected; a text-only report (no coordinates) is accepted
  - students can't delete another student's comment or "Helpful" their own comment
  - duplicate reactions are impossible
- End-to-end with Members 2/3 on an Android device: submit with 3 photos + 1 video, see it in My Reports and the Feed, comment, react, then check the Web Admin.

---

## 7. Rollout

1. Group reviews this document and answers **D1–D6**.
2. Member 4 writes `20261201000004_location_media_feed.sql` with comments explaining each part, plus the new tests. It is reviewed before being applied.
3. Apply on the shared Supabase project and run all tests (old + new).
4. Member 4 adds the repository methods in `lib/data/` on branch `feature/m4-feed-media-backend` and opens a Pull Request.
5. Members 2/3/5 wire the methods into the existing UI.
6. Update `API_CONTRACT.md` to v2.

**Out of scope for 0004 (later, if needed):** push notifications when the app is closed (FCM), editable display names, showing media in the Feed to other students, a dated status history (the UI timeline only shows the current status, so it isn't needed now).
