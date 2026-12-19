import 'dart:ui' show PathMetric;
import 'package:flutter/material.dart';
import '../controllers/planner_controller.dart';
import '../models/transit_models.dart';
import '../services/app_prefs.dart';
import '../services/error_diagnostics_service.dart';
import '../services/hk_location_search_service.dart';
import '../services/local_place_index.dart';
import '../services/location_service.dart';
import '../theme/app_tokens.dart';

enum _ActiveSearchField { none, origin, dest }

class PlannerSearchCard extends StatefulWidget {
  final PlannerController controller;
  final void Function(TransitPlace place)? onInlineSelectOrigin;
  final void Function(TransitPlace place)? onInlineSelectDest;
  final VoidCallback? onSwapPlaces;
  final VoidCallback onUseGps;
  final VoidCallback onPickDepartureTime;
  final VoidCallback onPlanRoutes;
  final VoidCallback? onToggleAllModes;
  final void Function(bool selected)? onToggleBusModes;
  final void Function(bool selected)? onToggleMtrModes;
  final void Function(bool selected)? onToggleFerryModes;
  final void Function(TransportMode mode, bool selected) onToggleMode;
  final void Function(bool isOrigin)? onFieldFocused;

  const PlannerSearchCard({
    super.key,
    required this.controller,
    this.onInlineSelectOrigin,
    this.onInlineSelectDest,
    this.onSwapPlaces,
    required this.onUseGps,
    required this.onPickDepartureTime,
    required this.onPlanRoutes,
    this.onToggleAllModes,
    this.onToggleBusModes,
    this.onToggleMtrModes,
    this.onToggleFerryModes,
    required this.onToggleMode,
    this.onFieldFocused,
  });

  @override
  State<PlannerSearchCard> createState() => _PlannerSearchCardState();
}

class _PlannerSearchCardState extends State<PlannerSearchCard> {
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final CancellableLocationSearchSession _geoSession =
      CancellableLocationSearchSession(
    debounceDuration: HkLocationSearchService.defaultDebounce,
  );

  _ActiveSearchField _activeField = _ActiveSearchField.none;
  List<TransitPlace> _geoSuggestions = const [];
  Map<String, String> _geoTypeById = const {};
  bool _isSearchingGeo = false;
  bool _offlineLocalOnlyHint = false;
  bool _showRadiusSlider = false;
  TransitPlace? _lastCtrlOrigin;
  TransitPlace? _lastCtrlDest;

  @override
  void initState() {
    super.initState();
    _lastCtrlOrigin = widget.controller.origin;
    _lastCtrlDest = widget.controller.dest;
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant PlannerSearchCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      _lastCtrlOrigin = widget.controller.origin;
      _lastCtrlDest = widget.controller.dest;
      widget.controller.addListener(_onControllerChanged);
    }
  }

  void _onControllerChanged() {
    final orig = widget.controller.origin;
    final dest = widget.controller.dest;
    final origChanged = orig != _lastCtrlOrigin;
    final destChanged = dest != _lastCtrlDest;
    _lastCtrlOrigin = orig;
    _lastCtrlDest = dest;
    if (!mounted) return;
    if ((_activeField == _ActiveSearchField.origin && origChanged) ||
        (_activeField == _ActiveSearchField.dest && destChanged)) {
      _closeInlineSearch();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _geoSession.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _openInlineSearch(_ActiveSearchField field) {
    LocalPlaceIndex.instance.ensureLoaded();
    widget.onFieldFocused?.call(field == _ActiveSearchField.origin);
    setState(() {
      _activeField = field;
      _searchCtrl.clear();
      _geoSuggestions = const [];
      _isSearchingGeo = false;
      _offlineLocalOnlyHint = false;
    });
    _geoSession.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  void _closeInlineSearch() {
    _geoSession.cancel();
    _searchFocus.unfocus();
    setState(() {
      _activeField = _ActiveSearchField.none;
      _searchCtrl.clear();
      _geoSuggestions = const [];
      _isSearchingGeo = false;
      _offlineLocalOnlyHint = false;
    });
  }

  (double?, double?) _gpsFixLatLng() {
    final gps =
        widget.controller.userGpsLocation ?? LocationService.cachedLatLng;
    if (gps != null) return (gps.latitude, gps.longitude);
    return (null, null);
  }

  void _onInlineQueryChanged(String q) {
    final trimmed = q.trim();
    if (trimmed.length < 2) {
      _geoSession.cancel();
      setState(() {
        _geoSuggestions = const [];
        _isSearchingGeo = false;
        _offlineLocalOnlyHint = false;
      });
      return;
    }

    final (refLat, refLng) = _gpsFixLatLng();
    final localSw = Stopwatch()..start();
    final localHits = LocalPlaceIndex.instance.searchWithDetails(
      trimmed,
      maxResults: 24,
      refLat: refLat,
      refLng: refLng,
    );
    final collapsedLocal = LocalPlaceIndex.mergeAndRankHits(
      localHits,
      const [],
      query: trimmed,
      refLat: refLat,
      refLng: refLng,
      maxResults: 10,
    );
    final local = collapsedLocal.map((h) => h.place).toList(growable: false);
    final localTypes = {for (final h in collapsedLocal) h.place.id: h.type};
    localSw.stop();
    final localMs = localSw.elapsedMilliseconds;
    ErrorDiagnosticsService.instance.recordLastSearchResults(
      trimmed,
      collapsedLocal.take(8).map((h) => h.toDiagnosticLine()).toList(),
    );
    setState(() {
      _geoSuggestions = local;
      _geoTypeById = localTypes;
      _offlineLocalOnlyHint = false;
    });

    if (!LocalPlaceIndex.instance.isLoaded) {
      LocalPlaceIndex.instance.ensureLoaded().then((_) {
        if (!mounted || _searchCtrl.text.trim() != trimmed) return;
        final (lat, lng) = _gpsFixLatLng();
        final refreshedHits = LocalPlaceIndex.instance.searchWithDetails(
          trimmed,
          maxResults: 24,
          refLat: lat,
          refLng: lng,
        );
        final collapsedRefreshed = LocalPlaceIndex.mergeAndRankHits(
          refreshedHits,
          const [],
          query: trimmed,
          refLat: lat,
          refLng: lng,
          maxResults: 10,
        );
        ErrorDiagnosticsService.instance.recordLastSearchResults(
          trimmed,
          collapsedRefreshed.take(8).map((h) => h.toDiagnosticLine()).toList(),
        );
        setState(() {
          _geoSuggestions =
              collapsedRefreshed.map((h) => h.place).toList(growable: false);
          _geoTypeById = {
            for (final h in collapsedRefreshed) h.place.id: h.type,
          };
        });
      });
    }

    if (!LocalPlaceIndex.instance.shouldQueryOnline(trimmed, local)) {
      _geoSession.cancel();
      if (_isSearchingGeo) setState(() => _isSearchingGeo = false);
      ErrorDiagnosticsService.instance.recordSearchTiming(localMs: localMs);
      return;
    }

    final onlineSw = Stopwatch()..start();
    _geoSession.search(
      q,
      maxResults: 12,
      landsDepartmentOnly: true,
      onLoadingChanged: (loading) {
        if (mounted) setState(() => _isSearchingGeo = loading);
      },
      onResults: (res) {
        if (!mounted) return;
        onlineSw.stop();
        ErrorDiagnosticsService.instance.recordSearchTiming(
          localMs: localMs,
          onlineMs: onlineSw.elapsedMilliseconds,
        );
        final (lat, lng) = _gpsFixLatLng();
        final mergedHits = LocalPlaceIndex.mergeAndRankHits(
          localHits,
          res,
          query: trimmed,
          refLat: lat,
          refLng: lng,
          maxResults: 10,
        );
        ErrorDiagnosticsService.instance.recordLastSearchResults(
          trimmed,
          mergedHits.take(8).map((h) => h.toDiagnosticLine()).toList(),
        );
        setState(() {
          _geoSuggestions =
              mergedHits.map((h) => h.place).toList(growable: false);
          _geoTypeById = {for (final h in mergedHits) h.place.id: h.type};
          _offlineLocalOnlyHint = res.isEmpty && local.isNotEmpty;
        });
      },
    );
  }

  Future<void> _onInlineQuerySubmitted(String q) async {
    final trimmed = q.trim();
    if (trimmed.length < 2) return;
    _geoSession.cancel();
    final (refLat, refLng) = _gpsFixLatLng();
    final localHits = LocalPlaceIndex.instance.searchWithDetails(
      trimmed,
      maxResults: 24,
      refLat: refLat,
      refLng: refLng,
    );
    final collapsedLocal = LocalPlaceIndex.mergeAndRankHits(
      localHits,
      const [],
      query: trimmed,
      refLat: refLat,
      refLng: refLng,
      maxResults: 10,
    );
    final local = collapsedLocal.map((h) => h.place).toList(growable: false);
    setState(() {
      _isSearchingGeo = true;
      _geoSuggestions = local;
      _geoTypeById = {for (final h in collapsedLocal) h.place.id: h.type};
      _offlineLocalOnlyHint = false;
    });
    final res = await HkLocationSearchService.searchLocations(
      trimmed,
      maxResults: 12,
      landsDepartmentOnly: false,
    );
    if (!mounted) return;
    final (lat, lng) = _gpsFixLatLng();
    final mergedHits = LocalPlaceIndex.mergeAndRankHits(
      localHits,
      res,
      query: trimmed,
      refLat: lat,
      refLng: lng,
      maxResults: 10,
    );
    ErrorDiagnosticsService.instance.recordLastSearchResults(
      trimmed,
      mergedHits.take(8).map((h) => h.toDiagnosticLine()).toList(),
    );
    setState(() {
      _isSearchingGeo = false;
      _geoSuggestions = mergedHits.map((h) => h.place).toList(growable: false);
      _geoTypeById = {for (final h in mergedHits) h.place.id: h.type};
      _offlineLocalOnlyHint = res.isEmpty && local.isNotEmpty;
    });
  }

  void _selectInlinePlace(TransitPlace place) {
    final field = _activeField;
    _closeInlineSearch();
    if (field == _ActiveSearchField.origin) {
      if (widget.onInlineSelectOrigin != null) {
        widget.onInlineSelectOrigin!(place);
      } else {
        widget.controller.setOrigin(place);
      }
    } else if (field == _ActiveSearchField.dest) {
      if (widget.onInlineSelectDest != null) {
        widget.onInlineSelectDest!(place);
      } else {
        widget.controller.setDest(place);
      }
    }
  }

  List<TransitPlace> _mergedSuggestions() {
    final q = _searchCtrl.text.trim();
    if (q.length < 2) {
      return const [];
    }
    // _geoSuggestions is already ranked and deduped by LocalPlaceIndex.mergeAndRankHits
    // (preserving local exact/alias-exact matches above online non-exact results).
    return _geoSuggestions.take(10).toList(growable: false);
  }

  IconData _iconForPlace(TransitPlace p) {
    if (p.id.startsWith('geo-')) return Icons.location_city;
    switch (p.category) {
      case PlaceCategory.mtr:
        return Icons.subway;
      case PlaceCategory.busStop:
        return Icons.directions_bus;
      case PlaceCategory.minibusStop:
        return Icons.airport_shuttle;
      case PlaceCategory.landmark:
        return Icons.place;
    }
  }

  Color _colorForPlace(TransitPlace p) {
    if (p.id.startsWith('geo-')) return const Color(0xFF0284C7);
    switch (p.category) {
      case PlaceCategory.mtr:
        return TransportMode.mtr.color;
      case PlaceCategory.busStop:
        return TransportMode.kmb.color;
      case PlaceCategory.minibusStop:
        return TransportMode.gmb.color;
      case PlaceCategory.landmark:
        return const Color(0xFF2563EB);
    }
  }

  String _badgeForPlace(TransitPlace p) {
    if (p.id.startsWith('geo-')) return '地政總署';
    final type = _geoTypeById[p.id];
    if (type != null) {
      return LocalPlaceIndex.labelForType(type, p.category);
    }
    return p.category.label;
  }

  Widget _buildInlineFieldInput(
    BuildContext context, {
    required bool isOrigin,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(
          child: TextField(
            key: ValueKey(isOrigin ? 'inline_origin_input' : 'inline_dest_input'),
            controller: _searchCtrl,
            focusNode: _searchFocus,
            textInputAction: TextInputAction.search,
            onChanged: _onInlineQueryChanged,
            onSubmitted: _onInlineQuerySubmitted,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
            decoration: InputDecoration(
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              filled: true,
              fillColor: colorScheme.primary.withValues(alpha: 0.08),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(
                  color: colorScheme.primary.withValues(alpha: 0.6),
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: colorScheme.primary, width: 1.4),
              ),
              hintText: isOrigin
                  ? '搜尋起點：大廈、屋苑、商場、車站...'
                  : '搜尋目的地：大廈、屋苑、商場、車站...',
              hintStyle: TextStyle(
                fontSize: 12.5,
                color: colorScheme.onSurfaceVariant,
              ),
              suffixIcon: _searchCtrl.text.isNotEmpty
                  ? IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 16,
                      tooltip: '清除',
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _searchCtrl.clear();
                        _onInlineQueryChanged('');
                      },
                    )
                  : null,
            ),
          ),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          padding: EdgeInsets.zero,
          iconSize: 17,
          tooltip: '收起',
          icon: const Icon(Icons.close),
          onPressed: _closeInlineSearch,
        ),
      ],
    );
  }

  /// Animates height changes of [child] (180 ms, easeOut). With
  /// MediaQuery.disableAnimations the child is returned unwrapped, so the
  /// change jumps in a single frame (AnimatedSize with Duration.zero asserts).
  Widget _heightAnim(BuildContext context, {required Widget child}) {
    if (MediaQuery.of(context).disableAnimations) return child;
    // Full-width SizedBox pins the width so only the height is animated
    // (AnimatedSize would otherwise also animate width changes on resize).
    return SizedBox(
      width: double.infinity,
      child: AnimatedSize(
        alignment: Alignment.topCenter,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final colorScheme = Theme.of(context).colorScheme;
    final tokens = AppTokens.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final prefs = AppPrefs.instance;
    final origin = controller.origin;
    final dest = controller.dest;
    if (origin == null || dest == null) {
      final err = controller.dbError;
      return Container(
        decoration: BoxDecoration(
          color: tokens.surface,
          border: Border(bottom: BorderSide(color: tokens.border, width: 1)),
        ),
        padding: const EdgeInsets.all(16),
        child: err != null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(err, style: TextStyle(color: tokens.danger)),
                  const SizedBox(height: 8),
                  ElevatedButton(
                    onPressed: () => controller.initDatabase(),
                    child: const Text('重試'),
                  ),
                ],
              )
            : const Row(
                children: [
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 12),
                  Text('正在載入路線資料…'),
                ],
              ),
      );
    }
    final originFav = prefs.isPlaceFavorite(origin.id);
    final destFav = prefs.isPlaceFavorite(dest.id);
    final editingOrigin = _activeField == _ActiveSearchField.origin;
    final editingDest = _activeField == _ActiveSearchField.dest;

    return Container(
      decoration: BoxDecoration(
        color: tokens.surface,
        border: Border(
          bottom: BorderSide(color: tokens.border, width: 1),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Animates the origin/swap/destination block when entering/leaving
          // inline editing (suggestion list is deliberately outside).
          _heightAnim(
            context,
            child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: tokens.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: tokens.borderStrong, width: 1),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Origin row
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
                          child: Row(
                            children: [
                              Padding(
                                padding: _activeField == _ActiveSearchField.none
                                    ? const EdgeInsets.only(top: 22)
                                    : const EdgeInsets.only(top: 9),
                                child: Container(
                                  width: 12,
                                  height: 12,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: tokens.ink,
                                      width: 3,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: editingOrigin
                                    ? ConstrainedBox(
                                        constraints: const BoxConstraints(minHeight: 38),
                                        child: _buildInlineFieldInput(context,
                                            isOrigin: true),
                                      )
                                    : PlannerPlaceTile(
                                        label: origin.isGps
                                            ? '起點 · 目前位置'
                                            : '起點',
                                        place: origin,
                                        outerSlotMargin: _activeField == _ActiveSearchField.none
                                            ? const EdgeInsets.only(top: 22)
                                            : const EdgeInsets.only(top: 9),
                                        onTap: () => _openInlineSearch(
                                            _ActiveSearchField.origin),
                                      ),
                              ),
                              if (!editingOrigin) ...[
                                Padding(
                                  padding: _activeField == _ActiveSearchField.none
                                      ? const EdgeInsets.only(top: 22)
                                      : const EdgeInsets.only(top: 9),
                                  child: IconButton(
                                    style: IconButton.styleFrom(
                                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    constraints: const BoxConstraints(
                                      minWidth: 40,
                                      minHeight: 40,
                                    ),
                                    padding: EdgeInsets.zero,
                                    tooltip: '使用目前 GPS 位置',
                                    onPressed: controller.isLocatingGps
                                        ? null
                                        : widget.onUseGps,
                                    icon: controller.isLocatingGps
                                        ? SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: tokens.brand,
                                            ),
                                          )
                                        : Icon(
                                            Icons.my_location,
                                            size: 20,
                                            color: tokens.brand,
                                          ),
                                  ),
                                ),
                                if (!origin.isGps)
                                  Padding(
                                    padding: _activeField == _ActiveSearchField.none
                                        ? const EdgeInsets.only(top: 22)
                                        : const EdgeInsets.only(top: 9),
                                    child: IconButton(
                                      style: IconButton.styleFrom(
                                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      ),
                                      constraints: const BoxConstraints(
                                        minWidth: 40,
                                        minHeight: 40,
                                      ),
                                      padding: EdgeInsets.zero,
                                      tooltip:
                                          originFav ? '取消收藏起點' : '收藏此起點',
                                      icon: Icon(
                                        originFav ? Icons.star : Icons.star_border,
                                        size: 20,
                                        color: originFav
                                            ? tokens.starActive
                                            : tokens.subtle,
                                      ),
                                      onPressed: () =>
                                          prefs.toggleFavoritePlace(origin),
                                    ),
                                  ),
                              ],
                            ],
                          ),
                        ),
                        SizedBox(
                          height: _activeField == _ActiveSearchField.none ? 44 : 18,
                          child: Stack(
                            clipBehavior: Clip.none,
                            alignment: Alignment.center,
                            children: [
                              Divider(
                                height: 1,
                                thickness: 1,
                                color: tokens.divider,
                              ),
                              if (_activeField == _ActiveSearchField.none)
                                OverflowBox(
                                  minWidth: 44,
                                  maxWidth: 44,
                                  minHeight: 44,
                                  maxHeight: 44,
                                  child: SizedBox(
                                    width: 44,
                                    height: 44,
                                    child: Semantics(
                                      label: '互換起點與目的地',
                                      button: true,
                                      child: Tooltip(
                                        message: '互換起點與目的地',
                                        child: Material(
                                          color: Colors.transparent,
                                          child: InkWell(
                                            borderRadius: BorderRadius.circular(22),
                                            onTap: widget.onSwapPlaces ??
                                                controller.swapPlaces,
                                            child: Center(
                                              child: Container(
                                                width: 32,
                                                height: 32,
                                                decoration: BoxDecoration(
                                                  color: tokens.surface,
                                                  shape: BoxShape.circle,
                                                  border: Border.all(
                                                    color: tokens.borderStrong,
                                                    width: 1,
                                                  ),
                                                ),
                                                child: Icon(
                                                  Icons.swap_vert,
                                                  size: 18,
                                                  color: tokens.ink,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        // Destination row
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
                          child: Row(
                            children: [
                              Padding(
                                padding: _activeField == _ActiveSearchField.none
                                    ? const EdgeInsets.only(bottom: 22)
                                    : const EdgeInsets.only(bottom: 9),
                                child: Container(
                                  width: 12,
                                  height: 12,
                                  decoration: BoxDecoration(
                                    color: tokens.ink,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: editingDest
                                    ? ConstrainedBox(
                                        constraints: const BoxConstraints(minHeight: 38),
                                        child: _buildInlineFieldInput(context,
                                            isOrigin: false),
                                      )
                                    : PlannerPlaceTile(
                                        label: '目的地',
                                        place: dest,
                                        outerSlotMargin: _activeField == _ActiveSearchField.none
                                            ? const EdgeInsets.only(bottom: 22)
                                            : const EdgeInsets.only(bottom: 9),
                                        onTap: () => _openInlineSearch(
                                            _ActiveSearchField.dest),
                                      ),
                              ),
                              if (!editingDest)
                                Padding(
                                  padding: _activeField == _ActiveSearchField.none
                                      ? const EdgeInsets.only(bottom: 22)
                                      : const EdgeInsets.only(bottom: 9),
                                  child: IconButton(
                                    style: IconButton.styleFrom(
                                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    constraints: const BoxConstraints(
                                      minWidth: 40,
                                      minHeight: 40,
                                    ),
                                    padding: EdgeInsets.zero,
                                    tooltip:
                                        destFav ? '取消收藏目的地' : '收藏此目的地',
                                    icon: Icon(
                                      destFav ? Icons.star : Icons.star_border,
                                      size: 20,
                                      color: destFav
                                          ? tokens.starActive
                                          : tokens.subtle,
                                    ),
                                    onPressed: () =>
                                        prefs.toggleFavoritePlace(dest),
                                  ),
                                ),
                            ],
                          ),
                        ),
                          ],
                        ),
                  ),
                ),
              ],
            ),
            ),
          ),

          // Autocomplete suggestions dropdown
          if (_activeField != _ActiveSearchField.none)
            _buildInlineSuggestionsList(context, colorScheme),

          const SizedBox(height: 8),

          // Two equal-width dropdown pills (time · passenger)
          Row(
            children: [
              Expanded(
                child: _compactControlPill(
                  context,
                  label: controller.formatDepartureLabel(),
                  onTap: widget.onPickDepartureTime,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _compactDropdownPill<PassengerType>(
                  context,
                  value: controller.passengerType,
                  items: PassengerType.values
                      .map((t) => DropdownMenuItem(
                            value: t,
                            child: Text(
                              t.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                                color: tokens.ink,
                              ),
                            ),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) controller.setPassengerType(v);
                  },
                ),
              ),
            ],
          ),

          const SizedBox(height: 6),

          // Transport filter (always visible) + expandable radius slider
          Row(
            children: [
              Expanded(
                child: Text(
                  '交通工具',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: tokens.muted,
                  ),
                ),
              ),
              Flexible(
                child: TextButton(
                  onPressed: () =>
                      setState(() => _showRadiusSlider = !_showRadiusSlider),
                  style: TextButton.styleFrom(
                    foregroundColor: tokens.brand,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(44, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          '半徑 ${controller.searchRadiusMeters.round()}m',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: tokens.brand,
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        _showRadiusSlider
                            ? Icons.expand_less
                            : Icons.expand_more,
                        size: 16,
                        color: tokens.brand,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (_showRadiusSlider)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 4),
              child: Row(
                children: [
                  Icon(Icons.directions_walk, size: 16, color: tokens.brand),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Slider(
                      value: controller.searchRadiusMeters.clamp(150, 1000),
                      min: 150,
                      max: 1000,
                      divisions: 17,
                      label: '${controller.searchRadiusMeters.round()}m',
                      onChanged: controller.setSearchRadius,
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 4,
            runSpacing: 6,
            children: [
              _buildAllModeChip(
                tokens: tokens,
                isDark: isDark,
                selected: controller.allModesEnabled,
                onTap: () {
                  if (widget.onToggleAllModes != null) {
                    widget.onToggleAllModes!();
                  } else {
                    controller.toggleAllModes();
                  }
                },
              ),
              _buildGroupModeChip(
                tokens: tokens,
                label: '巴士',
                dotColor: OperatorColors.kmb,
                selected: controller.busModesEnabled,
                onTap: () {
                  final next = !controller.busModesEnabled;
                  if (widget.onToggleBusModes != null) {
                    widget.onToggleBusModes!(next);
                  } else {
                    controller.toggleBusModes(next);
                  }
                },
              ),
              _buildGroupModeChip(
                tokens: tokens,
                label: '港鐵',
                dotColor: OperatorColors.mtrBrand,
                selected: controller.mtrModesEnabled,
                onTap: () {
                  final next = !controller.mtrModesEnabled;
                  if (widget.onToggleMtrModes != null) {
                    widget.onToggleMtrModes!(next);
                  } else {
                    controller.toggleMtrModes(next);
                  }
                },
              ),
              _buildGroupModeChip(
                tokens: tokens,
                label: '小巴',
                dotColor: OperatorColors.gmb,
                selected: controller.enabledModes.contains(TransportMode.gmb),
                onTap: () => widget.onToggleMode(
                  TransportMode.gmb,
                  !controller.enabledModes.contains(TransportMode.gmb),
                ),
              ),
              _buildGroupModeChip(
                tokens: tokens,
                label: '電車',
                dotColor: OperatorColors.tram,
                selected: controller.enabledModes.contains(TransportMode.tram),
                onTap: () => widget.onToggleMode(
                  TransportMode.tram,
                  !controller.enabledModes.contains(TransportMode.tram),
                ),
              ),
              _buildGroupModeChip(
                tokens: tokens,
                label: '渡輪',
                dotColor: OperatorColors.ferry,
                selected: controller.ferryModesEnabled,
                onTap: () {
                  final next = !controller.ferryModesEnabled;
                  if (widget.onToggleFerryModes != null) {
                    widget.onToggleFerryModes!(next);
                  } else {
                    controller.toggleFerryModes(next);
                  }
                },
              ),
            ],
          ),

          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: controller.isPlanning ? null : widget.onPlanRoutes,
              child: controller.isPlanning
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: tokens.onBrand,
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Text(
                          '搜尋路線中...',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                          ),
                        ),
                      ],
                    )
                  : Text(
                      controller.hasSearched ? '更新路線及班次' : '規劃路線',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 17,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAllModeChip({
    required AppPaletteTokens tokens,
    required bool isDark,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final selectedTextColor = isDark ? tokens.canvas : tokens.surface;
    return Semantics(
      label: '全部',
      selected: selected,
      button: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: SizedBox(
            height: 44,
            child: Center(
              widthFactor: 1,
              child: Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: selected ? tokens.ink : tokens.surface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: selected ? tokens.ink : tokens.borderStrong,
                    width: selected ? 1.5 : 1,
                  ),
                ),
                child: Center(
                  widthFactor: 1,
                  child: Text(
                    '全部',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? selectedTextColor : tokens.ink,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGroupModeChip({
    required AppPaletteTokens tokens,
    required String label,
    required Color dotColor,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final chipContent = Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 5.5),
      decoration: selected
          ? BoxDecoration(
              color: tokens.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: tokens.ink, width: 1.5),
            )
          : BoxDecoration(
              color: tokens.canvas,
              borderRadius: BorderRadius.circular(18),
            ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: selected ? dotColor : tokens.borderStrong,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 3.5),
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
              color: selected ? tokens.ink : tokens.muted,
              decoration:
                  selected ? TextDecoration.none : TextDecoration.lineThrough,
              decorationColor: tokens.muted,
            ),
          ),
        ],
      ),
    );

    return Semantics(
      label: label,
      selected: selected,
      button: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: SizedBox(
            height: 44,
            child: Center(
              widthFactor: 1,
              child: selected
                  ? chipContent
                  : CustomPaint(
                      painter: _DashedRRectPainter(
                        color: tokens.borderStrong,
                        radius: 18,
                      ),
                      child: chipContent,
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInlineSuggestionsList(
    BuildContext context,
    ColorScheme colorScheme,
  ) {
    if (_searchCtrl.text.trim().length < 2 && !_isSearchingGeo) {
      return const SizedBox.shrink();
    }
    final suggestions = _mergedSuggestions();

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        color: colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: colorScheme.outlineVariant,
            width: 0.9,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_isSearchingGeo) const LinearProgressIndicator(minHeight: 2),
            if (_offlineLocalOnlyHint && suggestions.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
                child: Text(
                  '離線：只顯示本地結果',
                  style: TextStyle(
                    fontSize: 11,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (suggestions.isEmpty)
              Padding(
                padding:
                    const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
                child: Text(
                  _isSearchingGeo
                      ? '正在透過地政總署地理搜尋 API 查詢全港地點...'
                      : '找不到相符的地政總署地點，請嘗試其他關鍵字',
                  style: TextStyle(
                    fontSize: 12,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: Builder(
                  builder: (context) {
                    final (gpsLat, gpsLng) = _gpsFixLatLng();
                    final tokens = AppTokens.of(context);
                    return ListView.separated(
                      shrinkWrap: true,
                      padding: EdgeInsets.zero,
                      itemCount: suggestions.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, idx) {
                        final p = suggestions[idx];
                        final color = _colorForPlace(p);
                        final String? distText = (gpsLat != null && gpsLng != null)
                            ? LocalPlaceIndex.formatResultDistance(
                                LocalPlaceIndex.distanceMeters(
                                  gpsLat,
                                  gpsLng,
                                  p.lat,
                                  p.lng,
                                ),
                              )
                            : null;
                        return ListTile(
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 2),
                          leading: CircleAvatar(
                            radius: 15,
                            backgroundColor: color.withValues(alpha: 0.14),
                            child: Icon(_iconForPlace(p), color: color, size: 16),
                          ),
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  p.nameZh,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (distText != null) ...[
                                const SizedBox(width: 6),
                                Text(
                                  distText,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                    color: tokens.muted,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: color.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  _badgeForPlace(p),
                                  style: TextStyle(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w600,
                                    color: color,
                                  ),
                                ),
                              ),
                            ],
                          ),
                      subtitle: Text(
                        p.nameEn.isNotEmpty &&
                                !p.subtitle
                                    .toLowerCase()
                                    .contains(p.nameEn.toLowerCase())
                            ? '${p.nameEn} · ${p.subtitle}'
                            : p.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11),
                      ),
                      onTap: () => _selectInlinePlace(p),
                    );
                      },
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _compactControlPill(
    BuildContext context, {
    required String label,
    required VoidCallback? onTap,
  }) {
    final tokens = AppTokens.of(context);
    return Material(
      color: tokens.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: tokens.borderStrong, width: 1),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: tokens.ink,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Icon(Icons.expand_more, size: 16, color: tokens.ink),
            ],
          ),
        ),
      ),
    );
  }

  Widget _compactDropdownPill<T>(
    BuildContext context, {
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    final selected = items.firstWhere(
      (e) => e.value == value,
      orElse: () => items.first,
    );
    final selectedLabel = selected.child is Text
        ? ((selected.child as Text).data ?? '')
        : value.toString();
    return PopupMenuButton<T>(
      initialValue: value,
      onSelected: onChanged,
      itemBuilder: (_) => [
        for (final item in items)
          if (item.value != null)
            PopupMenuItem<T>(
              value: item.value as T,
              child: item.child,
            ),
      ],
      child: _compactControlPill(
        context,
        label: selectedLabel,
        onTap: null,
      ),
    );
  }
}

class _DashedRRectPainter extends CustomPainter {
  final Color color;
  final double radius;

  const _DashedRRectPainter({
    required this.color,
    required this.radius,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    final path = Path()..addRRect(rrect);
    const dashLen = 4.0;
    const gapLen = 3.0;
    for (final PathMetric metric in path.computeMetrics()) {
      var dist = 0.0;
      while (dist < metric.length) {
        final next = (dist + dashLen).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(dist, next), paint);
        dist += dashLen + gapLen;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRRectPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.radius != radius;
}

class PlannerPlaceTile extends StatelessWidget {
  final String label;
  final TransitPlace place;
  final VoidCallback onTap;
  final EdgeInsetsGeometry outerSlotMargin;

  const PlannerPlaceTile({
    super.key,
    required this.label,
    required this.place,
    required this.onTap,
    this.outerSlotMargin = EdgeInsets.zero,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = AppTokens.of(context);
    return Padding(
      padding: outerSlotMargin,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 38),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    color: tokens.muted,
                    height: 1.2,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  place.nameZh,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: tokens.ink,
                    height: 1.25,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PlannerHighlightCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String routeTitle;
  final String bigStat;
  final String? secondaryStat;
  final String subStat;
  final Color accent;
  final bool isSelected;
  final VoidCallback onTap;

  const PlannerHighlightCard({
    super.key,
    required this.icon,
    required this.title,
    required this.routeTitle,
    required this.bigStat,
    this.secondaryStat,
    required this.subStat,
    required this.accent,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isSelected ? accent : colorScheme.outlineVariant,
          width: isSelected ? 1.4 : 0.8,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: IntrinsicHeight(
          child: Row(
            children: [
              Container(
                width: 3.5,
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(10),
                    bottomLeft: Radius.circular(10),
                  ),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(icon, size: 13, color: accent),
                          const SizedBox(width: 4),
                          Text(
                            title,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: accent,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              subStat,
                              textAlign: TextAlign.end,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: colorScheme.onSurfaceVariant,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(
                            bigStat,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          if (secondaryStat != null) ...[
                            const SizedBox(width: 5),
                            Expanded(
                              child: Text(
                                secondaryStat!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: colorScheme.onSurfaceVariant,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        routeTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
