# UTS Campus Safety Reporter

Flutter Android app for students to report campus safety/facility issues, plus a Flutter Web Admin for staff. Backend: Supabase (Auth, PostgreSQL + Data REST API, private Storage).

## Quick start
1. Copy `env.example.json` to `env.json` and fill in the Supabase URL and **publishable** key. `env.json` is git-ignored.
2. `flutter pub get`
3. Student app (Android): `flutter run --dart-define-from-file=env.json`
4. Web Admin (Chrome): `flutter run -d chrome -t lib/main_admin.dart --dart-define-from-file=env.json`

Android Studio: use the run configurations **Student App (Android)** and **Web Admin (Chrome)**.

## Backend (Member 4)
- Migrations: `supabase/migrations/` (apply in order in the Supabase SQL Editor)
- Security tests: `supabase/tests/rls_security_tests.sql`
- Contract for the team: [`docs/backend/API_CONTRACT.md`](docs/backend/API_CONTRACT.md)
- Shared data layer: `lib/data/` (models + repositories)
