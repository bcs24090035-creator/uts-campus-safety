# Migration 0005 — Web Admin v2.3 backend (Feed review, comment moderation, audit trail)

**From:** Member 4 → **for:** Member 2 (Web Admin v2.3, `feature/m2-admin-v23-integration`), Members 3/5 for awareness
**SQL:** `supabase/migrations/20261128000005_moderation_review.sql`
**Tests:** `supabase/tests/moderation_security_tests.sql` (22) — plus the updated 19 + 38 earlier tests

This answers the five "Member 4 coordination required" points in `WEB_ADMIN_V23_RELEASE_REVIEW.md`. **No Web Admin UI changes are needed.** The states below are exactly the ones the preview pages already use.

---

## 1. Decisions

| # | Decision |
|---|---|
| **D7** | **Show immediately, review afterwards.** New reports appear in the Campus Feed as *Awaiting review*, and new student comments appear as *Needs review*. Admins then **Publish/Approve** them, or **Hide** them. Students only lose sight of **Hidden** items. (One-line switch to "review first" if the group changes its mind: `feed_visible()` / `comment_visible()` in the migration.) |
| **D8** | Staff replies are comments with a `parent_id`. They are visible immediately, carry the staff badge, and show "Reply to …". Replies under a hidden comment are hidden too. |
| **D9** | Every admin action is written to `moderation_log`: report status, Feed state, comment state, staff comment/reply, comment deletion. It records who, what, from → to and when. Only admins can read it. Nobody can write it through the API. |

## 2. UI state → database value

| Web Admin preview enum | Database | Dart |
|---|---|---|
| `_PublicationState.awaitingReview / published / hidden` | `incident_reports.feed_status` = `awaiting_review / published / hidden` | `FeedStatus` |
| `_ModerationStatus.needsReview / visible / hidden` | `report_comments.status` = `needs_review / visible / hidden` | `CommentStatus` |
| `_ModerationComment.parentCommentId` / `replyTo` | `report_comments.parent_id`, `reply_to` (label) | `parentId`, `replyTo` |

`feed_hidden` from 0004 is replaced by `feed_status`. Old hidden reports became `hidden`, all others `awaiting_review`.

## 3. Button → call (`AdminModerationRepository`, admins only)

| Web Admin | Call |
|---|---|
| Feed Management list / filter chips | `fetchFeedQueue(FeedStatus.awaitingReview)` (or `.published` / `.hidden`) → `List<IncidentReport>` |
| Summary cards (both pages) | `fetchCounts()` → `ModerationCounts.feed[...]`, `.comments[...]` |
| **Publish** | `publish(reportId)` |
| **Hide** (report) | `hideFromFeed(reportId)` |
| **Return to review** | `returnToReview(reportId)` |
| Comments list / filter chips | `fetchComments(status: CommentStatus.needsReview)` → `List<ModerationComment>` (`reportCode`, `category`, `body`, `status`, `isStaff`, `authorLabel`, `authorEmail`, `helpfulCount`, `parentId`, `replyTo`) |
| **Approve** / **Hide** / **Restore** | `approve(id)` / `hide(id)` / `restore(id)` |
| **Reply as Campus Safety Team** | `replyAsStaff(reportId: ..., parentCommentId: ..., text: ...)` (blank replies are rejected, like the disabled button) |
| Audit trail (optional panel) | `fetchLog(reportId: ...)` → `ModerationLogEntry.summary`, e.g. "Feed: awaiting_review → published" |

A student account calling any of these gets "You do not have permission to do this." (`42501`), as tested in M03/M05.

## 4. Student app changes (small)

- `CommentRepository.addComment(reportId, text, parentId: ...)` now supports replies.
- `ReportComment` adds `parentId`, `replyTo`, `status`, so a reply can show "Reply to Student".
- The Feed and the comment counts automatically skip hidden items. No code change is needed for that.

## 5. Verification

| Check | Result |
|---|---|
| Migrations 0001 → 0005 on local PostgreSQL + Supabase stub | ✅ |
| `rls_security_tests` / `feed_media_security_tests` / `moderation_security_tests` | ✅ 19/19, 38/38, 22/22, twice in a row, zero leftover rows |
| Upgrade from a 0004 database with data (hidden report, existing comment) | ✅ converted correctly; re-applying 0005 is safe |
| `flutter analyze` / `flutter test` (Member 4 repo) | ✅ no issues / 26 pass |
| Shared Supabase project | ⏳ apply after this guide is shared, then run all three test files |
