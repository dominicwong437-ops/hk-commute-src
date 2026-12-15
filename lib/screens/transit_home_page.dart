import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import '../controllers/planner_controller.dart';
import '../l10n/app_strings.dart';
import '../models/transit_models.dart';
import '../services/app_prefs.dart';
import '../services/planner_input_persistence.dart';
import '../services/error_diagnostics_service.dart';
import '../services/local_place_index.dart';
import '../services/transit_database.dart';
import '../theme/app_tokens.dart';
import '../widgets/planner_search_card.dart';
import '../widgets/route_option_card.dart';
import '../widgets/settings_sheet.dart';
import 'nearby_map_screen.dart';
import 'route_search_screen.dart';
import 'traffic_news_screen.dart';

class TransitHomePage extends StatefulWidget {
  const TransitHomePage({super.key});

  @override
  State<TransitHomePage> createState() => _TransitHomePageState();
}

class _TransitHomePageState extends State<TransitHomePage>
    with WidgetsBindingObserver {
  final PlannerController _ctrl = PlannerController();
  final ScrollController _plannerScrollCtrl = ScrollController();
  final GlobalKey _routeListKey = GlobalKey();
  final GlobalKey<TrafficNewsTabState> _newsTabKey =
      GlobalKey<TrafficNewsTabState>();

  int _currentTab = 0; // 0: 規劃, 1: 路線, 2: 地圖, 3: 消息
  int _mapInitialSubTab = 0; // 0: 附近車站, 1: 特惠站
  bool _showBackToTop = false;
  bool _newsLoading = false;
  bool? _lastFocusedOrigin;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppPrefs.instance.addListener(_onStateChanged);
    _ctrl.addListener(_onStateChanged);
    _plannerScrollCtrl.addListener(_onPlannerScroll);
    _ctrl.initDatabase().then((_) {
      LocalPlaceIndex.instance.ensureLoaded().catchError(
        (Object e, StackTrace st) {
          ErrorDiagnosticsService.instance.recordError(e, st);
        },
      );
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _ctrl.flushPersistedInputs();
    } else if (state == AppLifecycleState.resumed) {
      ErrorDiagnosticsService.instance.markResumed();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _plannerScrollCtrl.removeListener(_onPlannerScroll);
    _plannerScrollCtrl.dispose();
    _ctrl.removeListener(_onStateChanged);
    _ctrl.dispose();
    AppPrefs.instance.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onPlannerScroll() {
    if (!_plannerScrollCtrl.hasClients) return;
    final show = _plannerScrollCtrl.offset > 220;
    if (show != _showBackToTop && mounted) {
      setState(() => _showBackToTop = show);
    }
  }

  void _scrollToPlannerTop() {
    if (!_plannerScrollCtrl.hasClients) return;
    _plannerScrollCtrl.animateTo(
      0,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
    );
  }

  void _applyFavoritePlace(TransitPlace place) {
    final resolved = PlannerInputPersistence.resolveAgainstDatabase(
          place,
          TransitDatabase.instance,
        ) ??
        place;
    if (_lastFocusedOrigin == true) {
      _ctrl.setOrigin(resolved);
    } else if (_lastFocusedOrigin == false) {
      _ctrl.setDest(resolved);
    } else if (_ctrl.origin == null) {
      _ctrl.setOrigin(resolved);
    } else if (_ctrl.dest == null) {
      _ctrl.setDest(resolved);
    } else {
      _ctrl.setDest(resolved);
    }
  }

  Future<void> _showFavoritePlaceMenu(
    BuildContext context,
    TransitPlace place,
  ) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final tokens = AppTokens.of(ctx);
        return Material(
          color: tokens.canvas,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      place.nameZh,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: tokens.ink,
                      ),
                    ),
                  ),
                ),
                ListTile(
                  leading: Icon(Icons.trip_origin, color: tokens.ink),
                  title: Text('設為起點', style: TextStyle(color: tokens.ink)),
                  onTap: () => Navigator.of(ctx).pop('origin'),
                ),
                ListTile(
                  leading: Icon(Icons.place, color: tokens.ink),
                  title: Text('設為終點', style: TextStyle(color: tokens.ink)),
                  onTap: () => Navigator.of(ctx).pop('dest'),
                ),
                ListTile(
                  leading: Icon(Icons.edit_outlined, color: tokens.ink),
                  title: Text('編輯', style: TextStyle(color: tokens.ink)),
                  onTap: () => Navigator.of(ctx).pop('edit'),
                ),
                ListTile(
                  leading: Icon(Icons.delete_outline, color: tokens.danger),
                  title: Text('刪除', style: TextStyle(color: tokens.danger)),
                  onTap: () => Navigator.of(ctx).pop('delete'),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'origin':
        _ctrl.setOrigin(place);
      case 'dest':
        _ctrl.setDest(place);
      case 'edit':
        await _editFavoritePlaceName(place);
      case 'delete':
        await AppPrefs.instance.removeFavoritePlace(place.id);
    }
  }

  Future<void> _editFavoritePlaceName(TransitPlace place) async {
    final newName = await showDialog<String>(
      context: context,
      builder: (ctx) => _EditFavoriteNameDialog(initialName: place.nameZh),
    );
    if (newName != null && newName.trim().isNotEmpty) {
      await AppPrefs.instance.renameFavoritePlace(place.id, newName);
    }
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
  }

  void _focusHighlightedRoute({
    required String sortKey,
    required RouteOption target,
  }) {
    _ctrl.focusHighlightedRoute(sortKey: sortKey, target: target);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _routeListKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
          alignment: 0.04,
        );
      }
    });
  }

  Future<void> _pickDepartureTime() async {
    final now = TransitDatabase.nowHongKong();
    final current = _ctrl.customDepartureHk ?? now;

    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text(
                '選擇出發時間（自動過濾該日及時段不服務路線）',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.access_time_filled),
              title: const Text('現在出發'),
              subtitle: const Text('使用即時香港時間及實時到站時間'),
              onTap: () => Navigator.pop(ctx, 'NOW'),
            ),
            ListTile(
              leading: const Icon(Icons.calendar_month),
              title: const Text('自訂日期及時間'),
              subtitle: const Text('可選擇今日或其他日子（星期一至日／公眾假期）及出發時間'),
              onTap: () => Navigator.pop(ctx, 'CUSTOM'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );

    if (choice == null || !mounted) return;
    if (choice == 'NOW') {
      _ctrl.setCustomDeparture(null);
    } else if (choice == 'CUSTOM') {
      final todayLocal = DateTime(now.year, now.month, now.day);
      final initialDate = DateTime(current.year, current.month, current.day);
      final pickedDate = await showDatePicker(
        context: context,
        initialDate:
            initialDate.isBefore(todayLocal.subtract(const Duration(days: 7)))
                ? todayLocal
                : initialDate,
        firstDate: todayLocal.subtract(const Duration(days: 7)),
        lastDate: todayLocal.add(const Duration(days: 90)),
        helpText: '選擇出發日期',
      );
      if (pickedDate == null || !mounted) return;

      final pickedTime = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(hour: current.hour, minute: current.minute),
        helpText: '選擇出發時間',
      );
      if (pickedTime == null || !mounted) return;

      _ctrl.setCustomDeparture(
        DateTime.utc(
          pickedDate.year,
          pickedDate.month,
          pickedDate.day,
          pickedTime.hour,
          pickedTime.minute,
        ),
      );
    }
  }

  Future<void> _planRoutes({bool explicitRefresh = false}) async {
    final ok = await _ctrl.planRoutes(explicitRefresh: explicitRefresh);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('路線規劃發生錯誤，請稍後再試')),
      );
    }
  }

  Future<void> _fetchLiveEtaForSingleRoute(RouteOption opt) async {
    final anyLive = await _ctrl.fetchLiveEtaForSingleRoute(opt);
    if (anyLive == false && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('暫時未有即時到站班次資料（可能非服務時段或網絡繁忙）'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _useGpsAsOrigin() async {
    final res = await _ctrl.useGpsAsOrigin();
    if (res == null || !mounted) return;
    if (res.place != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res.isCoarse
                ? '${AppStrings.locationCoarseNotice}：${res.place!.nameZh}'
                : '已用 GPS 設定起點：${res.place!.nameZh}',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(res.errorMessage ?? 'GPS 定位失敗'),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  void _setPlaceFromSubTab(TransitPlace place, bool isOrigin) {
    if (isOrigin) {
      _ctrl.setOrigin(place);
    } else {
      _ctrl.setDest(place);
    }
    setState(() => _currentTab = 0);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已將「${place.nameZh}」設為${isOrigin ? "起點" : "目的地"}'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _openSettings() {
    showAppSettingsSheet(
      context,
      onCacheCleared: () {
        if (!mounted) return;
        _ctrl.clearEtaChecked();
        if (_ctrl.origin != null && _ctrl.dest != null) {
          _planRoutes(explicitRefresh: true);
        }
      },
      onResetPlannerInputs: () async {
        if (!mounted) return;
        await _ctrl.resetInputsToDefaults();
      },
    );
  }

  bool _mapTabMounted = false;
  bool _newsTabMounted = false;

  Widget _buildActiveBody(BuildContext context) {
    if (_currentTab == 2) {
      _mapTabMounted = true;
    } else if (_currentTab == 3) {
      _newsTabMounted = true;
    }
    const tabNames = ['planning', 'routes', 'map', 'messages'];
    if (_currentTab >= 0 && _currentTab < tabNames.length) {
      ErrorDiagnosticsService.instance.currentTab = tabNames[_currentTab];
    }
    return IndexedStack(
      index: _currentTab,
      children: [
        _buildPlannerTabWithBoundary(context),
        RouteSearchTab(
          userGpsLocation: _ctrl.userGpsLocation,
          onPickPlaceForPlanner: _setPlaceFromSubTab,
        ),
        _mapTabMounted
            ? NearbyMapTab(
                initialCenter: LatLng(
                  _ctrl.origin?.lat ?? 22.3193,
                  _ctrl.origin?.lng ?? 114.1694,
                ),
                userGpsLocation: _ctrl.userGpsLocation,
                searchRadiusMeters: _ctrl.searchRadiusMeters,
                initialBottomTab: _mapInitialSubTab,
                isVisible: _currentTab == 2,
                onRadiusChanged: _ctrl.setSearchRadius,
                onUserGpsUpdated: _ctrl.setUserGpsLocation,
                onPickPlaceForPlanner: _setPlaceFromSubTab,
              )
            : const SizedBox.shrink(),
        _newsTabMounted
            ? TrafficNewsTab(
                key: _newsTabKey,
                isVisible: _currentTab == 3,
                onLoadingChanged: (v) {
                  if (mounted && _newsLoading != v) {
                    setState(() => _newsLoading = v);
                  }
                },
              )
            : const SizedBox.shrink(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_ctrl.dbError != null) {
      return Scaffold(
        backgroundColor: AppTokens.of(context).canvas,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 42, color: Colors.red),
                const SizedBox(height: 12),
                Text(_ctrl.dbError!, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _ctrl.initDatabase,
                  child: const Text('重試'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (!_ctrl.dbReady) {
      return Scaffold(
        backgroundColor: AppTokens.of(context).canvas,
        body: const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(strokeWidth: 2.5),
              SizedBox(height: 14),
              Text('載入車站資料中...', style: TextStyle(fontSize: 13)),
            ],
          ),
        ),
      );
    }

    const tabTitles = [
      '',
      '路線及車站',
      '附近地圖',
      '特別交通消息',
    ];
    final prefs = AppPrefs.instance;
    final tokens = AppTokens.of(context);

    return Scaffold(
      backgroundColor: tokens.canvas,
      extendBody: true,
      appBar: AppBar(
        toolbarHeight: 56,
        titleSpacing: 16,
        title: Text(
          tabTitles[_currentTab],
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 20,
            letterSpacing: 0.2,
            color: tokens.ink,
          ),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(
            height: 1,
            thickness: 1,
            color: tokens.border,
          ),
        ),
        actions: [
          if (_currentTab == 0) ...[
            _AppBarCircleToggle(
              tooltip: prefs.avoidHighFareRoutes
                  ? '${AppStrings.avoidHighFareRoutesTitle()}（已開啟）'
                  : '${AppStrings.avoidHighFareRoutesTitle()}（已關閉）',
              icon: Icons.savings_outlined,
              selected: prefs.avoidHighFareRoutes,
              tokens: tokens,
              onTap: () {
                AppPrefs.instance
                    .setAvoidHighFareRoutes(!prefs.avoidHighFareRoutes);
              },
            ),
            const SizedBox(width: 6),
          ],
          _AppBarCircleToggle(
            tooltip: prefs.ecoDataSaver
                ? '${AppStrings.autoEcoActiveTooltip}（已開啟）'
                : '${AppStrings.autoEcoActiveTooltip}（已關閉）',
            icon: Icons.eco_outlined,
            selected: prefs.ecoDataSaver,
            tokens: tokens,
            onTap: () {
              AppPrefs.instance.setEcoDataSaver(!prefs.ecoDataSaver);
            },
          ),
          const SizedBox(width: 2),
          if (_currentTab == 3)
            IconButton(
              tooltip: '更新',
              icon: _newsLoading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(Icons.refresh, size: 22, color: tokens.ink),
              onPressed: _newsLoading
                  ? null
                  : () => _newsTabKey.currentState?.refresh(),
            ),
          IconButton(
            tooltip: '顯示及設定（字體：${prefs.fontSize.label}）',
            icon: Icon(Icons.tune, size: 22, color: tokens.ink),
            onPressed: _openSettings,
          ),
          if (_currentTab == 0 && _ctrl.hasSearched)
            IconButton(
              tooltip: '更新班次',
              icon: Icon(Icons.refresh, size: 22, color: tokens.ink),
              onPressed: () => _planRoutes(explicitRefresh: true),
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          if (_currentTab == 0 && prefs.badWeatherMode)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.infoBg,
                border: Border(
                  bottom: BorderSide(color: tokens.infoBorder, width: 1),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.thunderstorm_outlined,
                    size: 16,
                    color: tokens.infoInk,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: '惡劣天氣自動避雨',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          TextSpan(text: ' · 優先少步行路線'),
                        ],
                      ),
                      style: TextStyle(
                        fontSize: 13,
                        color: tokens.infoInk,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(child: _buildActiveBody(context)),
        ],
      ),
      floatingActionButton: (_currentTab == 0 && _showBackToTop)
          ? FloatingActionButton.small(
              heroTag: 'planner_back_to_top',
              tooltip: '返回最頂搜尋卡片',
              onPressed: _scrollToPlannerTop,
              child: const Icon(Icons.arrow_upward),
            )
          : null,
      bottomNavigationBar: _FloatingCapsuleNav(
        selectedIndex: _currentTab,
        onDestinationSelected: (idx) => setState(() {
          if (idx == 2 && _currentTab != 2) {
            _mapInitialSubTab = 0;
          }
          _currentTab = idx;
        }),
      ),
    );
  }

  Widget _buildPlannerTabWithBoundary(BuildContext context) {
    try {
      return _buildPlannerTab(context);
    } catch (e, st) {
      debugPrint('[PlanningTabBoundary] $e\n$st');
      ErrorDiagnosticsService.instance.recordError(e, st);
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 40, color: Colors.grey),
              const SizedBox(height: 12),
              const Text(
                '規劃頁面載入發生錯誤',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
              ElevatedButton(
                onPressed: () async {
                  await _ctrl.resetInputsToDefaults();
                  if (mounted) setState(() {});
                },
                child: const Text('重試'),
              ),
            ],
          ),
        ),
      );
    }
  }

  Widget _buildPlannerTab(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final tokens = AppTokens.of(context);
    final prefs = AppPrefs.instance;
    final visibleRoutes = _ctrl.getFilteredSortedRoutes();
    final highlights = _ctrl.cheapestAndFastest(visibleRoutes);
    final cheapest = highlights.cheapest;
    final fastest = highlights.fastest;
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return RefreshIndicator(
      onRefresh: () => _planRoutes(explicitRefresh: true),
      child: ListView(
        controller: _plannerScrollCtrl,
        padding: EdgeInsets.only(bottom: 110 + bottomInset),
        children: [
          PlannerSearchCard(
            controller: _ctrl,
            onInlineSelectOrigin: (place) {
              _ctrl.setOrigin(place);
            },
            onInlineSelectDest: (place) {
              _ctrl.setDest(place);
            },
            onSwapPlaces: () {
              _ctrl.swapPlaces();
              if (_ctrl.hasSearched && _ctrl.origin != null && _ctrl.dest != null) {
                _planRoutes();
              }
            },
            onUseGps: _useGpsAsOrigin,
            onPickDepartureTime: _pickDepartureTime,
            onPlanRoutes: () =>
                _planRoutes(explicitRefresh: _ctrl.hasSearched),
            onToggleAllModes: () {
              final shouldReplan = _ctrl.toggleAllModes();
              if (shouldReplan) _planRoutes();
            },
            onToggleBusModes: (val) {
              final shouldReplan = _ctrl.toggleBusModes(val);
              if (shouldReplan) _planRoutes();
            },
            onToggleMtrModes: (val) {
              final shouldReplan = _ctrl.toggleMtrModes(val);
              if (shouldReplan) _planRoutes();
            },
            onToggleFerryModes: (val) {
              final shouldReplan = _ctrl.toggleFerryModes(val);
              if (shouldReplan) _planRoutes();
            },
            onToggleMode: (m, val) {
              final shouldReplan = _ctrl.toggleMode(m, val);
              if (shouldReplan) _planRoutes();
            },
            onFieldFocused: (isOrigin) => _lastFocusedOrigin = isOrigin,
          ),

          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
          if (prefs.favoritePlaces.isNotEmpty) ...[
            Text(
              '收藏地點',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: tokens.muted,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: prefs.favoritePlaces.map((place) {
                return Material(
                  color: tokens.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(color: tokens.border, width: 1),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: () => _applyFavoritePlace(place),
                    onLongPress: () => _showFavoritePlaceMenu(context, place),
                    child: SizedBox(
                      height: 40,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Center(
                          widthFactor: 1,
                          child: Text(
                            '★ ${place.nameZh}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              color: tokens.ink,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 12),
          ],
          // Recent search history
          if (prefs.recentTrips.isNotEmpty) ...[
            Row(
              children: [
                Text(
                  '最近搜尋',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: prefs.clearRecentTrips,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  child: const Text('清除', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            ShaderMask(
              shaderCallback: (Rect bounds) {
                return const LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [Colors.white, Colors.white, Colors.transparent],
                  stops: [0.0, 0.90, 1.0],
                ).createShader(bounds);
              },
              blendMode: BlendMode.dstIn,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.only(right: 20),
                child: Row(
                  children: prefs.recentTrips.map((rec) {
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ActionChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(
                          '${rec.origin.nameZh} → ${rec.dest.nameZh}',
                          style: const TextStyle(fontSize: 13),
                        ),
                        onPressed: () {
                          final db = TransitDatabase.instance;
                          final resolvedOrig =
                              PlannerInputPersistence.resolveAgainstDatabase(
                                    rec.origin,
                                    db,
                                  ) ??
                                  rec.origin;
                          final resolvedDest =
                              PlannerInputPersistence.resolveAgainstDatabase(
                                    rec.dest,
                                    db,
                                  ) ??
                                  rec.dest;
                          _ctrl.setOrigin(resolvedOrig);
                          _ctrl.setDest(resolvedDest);
                          _planRoutes();
                        },
                      ),
                    );
                  }).toList(),
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],

          if (_ctrl.hasSearched) ...[
            if (!_ctrl.isPlanning && fastest != null) ...[
              Builder(builder: (context) {
                final depTime = _ctrl.effectiveDepartureHk();
                final fastestMin = _ctrl.fastestTimeMinForRanking(fastest);
                final fastestFare = _ctrl.fastestFareForHighlight(fastest);
                final fastestArr =
                    PlannerController.formatArrivalTime(depTime, fastestMin);
                final cheapestFare = cheapest != null
                    ? _ctrl.cheapestFareForRanking(cheapest)
                    : null;
                final cheapestMin = cheapest != null
                    ? _ctrl.cheapestTimeMinForHighlight(cheapest)
                    : null;
                final cheapestArr = cheapestMin != null
                    ? PlannerController.formatArrivalTime(depTime, cheapestMin)
                    : null;
                return Row(
                  children: [
                    if (cheapest != null &&
                        cheapestFare != null &&
                        cheapestMin != null &&
                        cheapestArr != null) ...[
                      Expanded(
                        child: PlannerHighlightCard(
                          icon: Icons.savings_outlined,
                          title: '最平',
                          routeTitle: cheapest.title,
                          bigStat: cheapest.hasUnknownFare
                              ? '車資待定'
                              : '\$${cheapestFare.toStringAsFixed(1)}',
                          secondaryStat: '約 $cheapestMin 分鐘',
                          subStat: '預計 $cheapestArr 到達',
                          accent: const Color(0xFF059669),
                          isSelected: _ctrl.sortBy == 'cheapest',
                          onTap: () => _focusHighlightedRoute(
                            sortKey: 'cheapest',
                            target: cheapest,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: PlannerHighlightCard(
                        icon: Icons.bolt,
                        title: '最快',
                        routeTitle: fastest.title,
                        bigStat: '$fastestMin 分鐘',
                        secondaryStat: fastest.hasUnknownFare
                            ? '車資待定'
                            : '\$${fastestFare.toStringAsFixed(1)}',
                        subStat: '預計 $fastestArr 到達',
                        accent: const Color(0xFF2563EB),
                        isSelected: _ctrl.sortBy == 'fastest',
                        onTap: () => _focusHighlightedRoute(
                          sortKey: 'fastest',
                          target: fastest,
                        ),
                      ),
                    ),
                  ],
                );
              }),
              const SizedBox(height: 10),
            ],
            Container(
              key: _routeListKey,
              child: RouteSortBar(
                selectedSort: _ctrl.sortBy,
                onSelected: _ctrl.setSortBy,
              ),
            ),
            if (_ctrl.lastUpdated != null && !_ctrl.isPlanning)
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 8),
                child: Text(
                  '${_ctrl.formatDepartureLabel()} · ${_ctrl.paymentMethod.shortLabel} · 共 ${visibleRoutes.length} 個方案',
                  style: TextStyle(
                    fontSize: 12,
                    color: tokens.muted,
                  ),
                  textAlign: TextAlign.right,
                ),
              )
            else
              const SizedBox(height: 10),
            if (_ctrl.isPlanning)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child:
                    Center(child: CircularProgressIndicator(strokeWidth: 2.5)),
              )
            else if (visibleRoutes.isEmpty)
              PlannerEmptyStateNotice(
                message: _ctrl.emptyResultMessage(),
              )
            else
              for (var i = 0; i < visibleRoutes.length; i++) ...[
                Builder(builder: (context) {
                  final badges =
                      _ctrl.cardTagBadges(visibleRoutes[i], visibleRoutes);
                  return RouteOptionCard(
                    route: visibleRoutes[i],
                    controller: _ctrl,
                    isPrimary: i == 0,
                    isCheapest: badges.isCheapest,
                    isFastest: badges.isFastest,
                    onRefreshLiveEta: () =>
                        _fetchLiveEtaForSingleRoute(visibleRoutes[i]),
                    onPickPlaceForPlanner: _setPlaceFromSubTab,
                  );
                }),
              ],
          ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FloatingCapsuleNav extends StatelessWidget {
  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;

  const _FloatingCapsuleNav({
    required this.selectedIndex,
    required this.onDestinationSelected,
  });

  static const _tabs = [
    (
      label: '規劃',
      icon: Icons.alt_route_outlined,
      selectedIcon: Icons.alt_route,
    ),
    (
      label: '路線',
      icon: Icons.directions_bus_outlined,
      selectedIcon: Icons.directions_bus,
    ),
    (
      label: '地圖',
      icon: Icons.map_outlined,
      selectedIcon: Icons.map,
    ),
    (
      label: '消息',
      icon: Icons.notifications_none,
      selectedIcon: Icons.notifications,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tokens = AppTokens.of(context);
    final safeBottom = MediaQuery.viewPaddingOf(context).bottom;
    final capsuleBg = tokens.navBg;
    final unselectedColor =
        isDark ? tokens.muted : AppTokens.light.borderStrong;
    final pillBg = AppTokens.light.surface;
    final pillInk = AppTokens.light.ink;
    final hideLabelAtVeryLargeScale =
        MediaQuery.textScalerOf(context).scale(14) >= 27.0;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 20 + safeBottom),
      child: Container(
        height: 60,
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: capsuleBg,
          borderRadius: BorderRadius.circular(30),
          boxShadow: [
            BoxShadow(
              color: AppTokens.light.navBg.withValues(alpha: isDark ? 0.40 : 0.18),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          children: [
            for (var i = 0; i < _tabs.length; i++)
              Expanded(
                flex: i == selectedIndex && !hideLabelAtVeryLargeScale ? 2 : 1,
                child: _buildTabItem(
                  context: context,
                  index: i,
                  selected: i == selectedIndex,
                  pillBg: pillBg,
                  pillInk: pillInk,
                  unselectedColor: unselectedColor,
                  hideLabel: hideLabelAtVeryLargeScale,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabItem({
    required BuildContext context,
    required int index,
    required bool selected,
    required Color pillBg,
    required Color pillInk,
    required Color unselectedColor,
    required bool hideLabel,
  }) {
    final tab = _tabs[index];
    return Semantics(
      label: tab.label,
      selected: selected,
      button: true,
      child: Tooltip(
        message: tab.label,
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: () => onDestinationSelected(index),
          child: Container(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 48),
            padding: EdgeInsets.symmetric(
              horizontal: selected && !hideLabel ? 12 : 4,
            ),
            decoration: selected
                ? BoxDecoration(
                    color: pillBg,
                    borderRadius: BorderRadius.circular(24),
                  )
                : null,
            child: Center(
              child: selected && !hideLabel
                  ? FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(tab.selectedIcon, size: 20, color: pillInk),
                          const SizedBox(width: 6),
                          Text(
                            tab.label,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: pillInk,
                            ),
                          ),
                        ],
                      ),
                    )
                  : Icon(
                      selected ? tab.selectedIcon : tab.icon,
                      size: 22,
                      color: selected ? pillInk : unselectedColor,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AppBarCircleToggle extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final bool selected;
  final AppPaletteTokens tokens;
  final VoidCallback onTap;

  const _AppBarCircleToggle({
    required this.tooltip,
    required this.icon,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: tooltip,
      toggled: selected,
      button: true,
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected ? tokens.positiveBg : tokens.surface,
                    border: Border.all(
                      color: selected ? tokens.positive : tokens.border,
                      width: selected ? 1.5 : 1.0,
                    ),
                  ),
                  child: Icon(
                    icon,
                    size: 20,
                    color: selected ? tokens.positive : tokens.muted,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EditFavoriteNameDialog extends StatefulWidget {
  final String initialName;
  const _EditFavoriteNameDialog({required this.initialName});

  @override
  State<_EditFavoriteNameDialog> createState() =>
      _EditFavoriteNameDialogState();
}

class _EditFavoriteNameDialogState extends State<_EditFavoriteNameDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.initialName);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('編輯收藏地點'),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        decoration: const InputDecoration(labelText: '地點名稱'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_ctrl.text),
          child: const Text('儲存'),
        ),
      ],
    );
  }
}
