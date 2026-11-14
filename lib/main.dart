// Entry point for the STUDENT Android app.
// Placeholder only - Member 1 (Auth) and Member 2 (Dashboard) own this app's
// screens. It already initialises Supabase so everyone can use the shared
// repositories in lib/data/.
//
// Run:  flutter run --dart-define-from-file=env.json
import 'package:flutter/material.dart';

import 'core/supabase_config.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (SupabaseConfig.isConfigured) {
    await SupabaseConfig.initialize();
  }
  runApp(const StudentApp());
}

class StudentApp extends StatelessWidget {
  const StudentApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'UTS Campus Safety Reporter',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1F4E79)),
        useMaterial3: true,
      ),
      home: Scaffold(
        appBar: AppBar(title: const Text('UTS Campus Safety Reporter')),
        body: Center(
          child: Text(SupabaseConfig.isConfigured
              ? 'Student app placeholder (Members 1-3, 5).'
              : 'Supabase not configured: run with --dart-define-from-file=env.json'),
        ),
      ),
    );
  }
}
