import 'package:flutter/material.dart';
import 'screens/transit_home_page.dart';
import 'services/app_prefs.dart';
import 'services/auto_environment_service.dart';
import 'services/hot_update_service.dart';
import 'services/remote_data_service.dart';
import 'services/place_names.dart';
import 'services/planner_input_persistence.dart';
import 'services/zone_service.dart';
import 'theme/app_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await AppPrefs.instance.ensureLoaded();
  } catch (e, st) {
    debugPrint('[Startup] Preload AppPrefs failed: $e\n$st');
  }
  try {
    await PlannerInputPersistence.instance.preload();
  } catch (e, st) {
    debugPrint('[Startup] Preload PlannerInputPersistence failed: $e\n$st');
  }
  runApp(const HkTransitApp());
}

class HkTransitApp extends StatefulWidget {
  const HkTransitApp({super.key});

  /// Maximum combined (system × app) text scale factor to avoid severe layout overflow.
  static const double maxCombinedTextScale = 2.0;

  /// Computes effective text scale as `systemScale * appScale`, clamped to
  /// `[0.8, maxScale]`.
  static double effectiveTextScale(
    TextScaler systemScaler,
    double appScale, {
    double maxScale = maxCombinedTextScale,
  }) {
    final combined = systemScaler.scale(1.0) * appScale;
    return combined.clamp(0.8, maxScale).toDouble();
  }

  /// Runs app startup initialization with isolated error boundaries so that
  /// failure in any step (prefs, weather/env, hot-update) never causes a white screen.
  static Future<void> runStartupSequence({
    Future<void> Function()? loadPrefs,
    Future<void> Function()? refreshEnv,
    Future<void> Function()? initHotUpdate,
  }) async {
    try {
      await (loadPrefs ?? AppPrefs.instance.ensureLoaded)();
    } catch (e, st) {
      debugPrint('[Startup] AppPrefs.ensureLoaded failed: $e\n$st');
    }
    try {
      await (refreshEnv ?? AutoEnvironmentService.instance.refreshAll)();
    } catch (e, st) {
      debugPrint('[Startup] AutoEnvironmentService.refreshAll failed: $e\n$st');
    }
    try {
      await (initHotUpdate ?? HotUpdateService.instance.init)();
      RemoteDataService.instance.checkForUpdatesInBackground();
    } catch (e, st) {
      debugPrint('[Startup] HotUpdateService.init failed: $e\n$st');
    }
    try {
      await PlaceNames.instance.load();
    } catch (e, st) {
      debugPrint('[Startup] PlaceNames.load failed: $e\n$st');
    }
    try {
      await ZoneService.instance.load();
    } catch (e, st) {
      debugPrint('[Startup] ZoneService.load failed: $e\n$st');
    }
  }

  @override
  State<HkTransitApp> createState() => _HkTransitAppState();
}

class _HkTransitAppState extends State<HkTransitApp> {
  @override
  void initState() {
    super.initState();
    HkTransitApp.runStartupSequence().catchError((Object e, StackTrace st) {
      debugPrint('[Startup] Unexpected startup error: $e\n$st');
    });
    AppPrefs.instance.addListener(_onPrefsChanged);
  }

  @override
  void dispose() {
    AppPrefs.instance.removeListener(_onPrefsChanged);
    super.dispose();
  }

  void _onPrefsChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final scale = AppPrefs.instance.fontSize.scaleFactor;
    return MaterialApp(
      title: 'HK Commute',
      debugShowCheckedModeBanner: false,
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        final effective = HkTransitApp.effectiveTextScale(mq.textScaler, scale);
        return MediaQuery(
          data: mq.copyWith(textScaler: TextScaler.linear(effective)),
          child: child ?? const SizedBox.shrink(),
        );
      },
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: AppPrefs.instance.themeMode,
      home: const TransitHomePage(),
    );
  }
}
