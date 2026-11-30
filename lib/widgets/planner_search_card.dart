import '../l10n/app_strings.dart';
import '../services/auto_environment_service.dart';
import '../services/error_diagnostics_service.dart';
import '../services/hk_location_search_service.dart';
import '../services/local_place_index.dart';
import 'package:flutter/material.dart';
import '../controllers/planner_controller.dart';
import '../models/transit_models.dart';
import '../services/app_prefs.dart';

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

  @override
  void dispose() {
    _geoSession.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _openInlineSearch(_ActiveSearchField field) {
    LocalPlaceIndex.instance.ensureLoaded();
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

  (double?, double?) _referenceLatLng() {
    final gps = widget.controller.userGpsLocation;
    if (gps != null) return (gps.latitude, gps.longitude);
    final other = _activeField == _ActiveSearchField.origin
        ? widget.controller.dest
        : widget.controller.origin;
    if (other != null) return (other.lat, other.lng);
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

    final (refLat, refLng) = _referenceLatLng();
    final localSw = Stopwatch()..start();
    final localHits = LocalPlaceIndex.instance.searchWithDetails(
      trimmed,
      maxResults: 24,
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
        final refreshedHits = LocalPlaceIndex.instance.searchWithDetails(
          trimmed,
          maxResults: 24,
        );
        final collapsedRefreshed = LocalPlaceIndex.mergeAndRankHits(
          refreshedHits,
          const [],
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
        final mergedHits = LocalPlaceIndex.mergeAndRankHits(
          localHits,
          res,
          query: trimmed,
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
    final localHits = LocalPlaceIndex.instance.searchWithDetails(
      trimmed,
      maxResults: 24,
    );
    final collapsedLocal = LocalPlaceIndex.mergeAndRankHits(
      localHits,
      const [],
      query: trimmed,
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
    final mergedHits = LocalPlaceIndex.mergeAndRankHits(
      localHits,
      res,
      query: trimmed,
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

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final colorScheme = Theme.of(context).colorScheme;
    final prefs = AppPrefs.instance;
    final origin = controller.origin;
    final dest = controller.dest;
    if (origin == null || dest == null) {
      final err = controller.dbError;
      return Container(
        decoration: BoxDecoration(
          color: colorScheme.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colorScheme.outlineVariant, width: 0.8),
        ),
        padding: const EdgeInsets.all(16),
        child: err != null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(err, style: TextStyle(color: colorScheme.error)),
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
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colorScheme.outlineVariant, width: 0.8),
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Vertical transit route track connecting origin to destination
              SizedBox(
                width: 16,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: const Color(0xFF059669),
                          width: 2.2,
                        ),
                      ),
                    ),
                    Container(
                      width: 1.5,
                      height: 36,
                      margin: const EdgeInsets.symmetric(vertical: 3),
                      color: colorScheme.outlineVariant,
                    ),
                    Container(
                      width: 9,
                      height: 9,
                      decoration: const BoxDecoration(
                        color: Color(0xFFDC2626),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  children: [
                    // Origin row — turns into inline input box when searching origin
                    SizedBox(
                      height: 44,
                      child: editingOrigin
                          ? _buildInlineFieldInput(context, isOrigin: true)
                          : Row(
                              children: [
                                Expanded(
                                  child: PlannerPlaceTile(
                                    label: origin.isGps ? '起點 · 目前位置' : '起點',
                                    place: origin,
                                    onTap: () => _openInlineSearch(
                                        _ActiveSearchField.origin),
                                  ),
                                ),
                                if (!origin.isGps)
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    constraints: const BoxConstraints(
                                      minWidth: 30,
                                      minHeight: 30,
                                    ),
                                    padding: EdgeInsets.zero,
                                    tooltip:
                                        originFav ? '取消收藏起點' : '收藏此起點',
                                    icon: Icon(
                                      originFav
                                          ? Icons.star
                                          : Icons.star_border,
                                      size: 17,
                                      color: originFav
                                          ? Colors.amber.shade700
                                          : colorScheme.onSurfaceVariant,
                                    ),
                                    onPressed: () =>
                                        prefs.toggleFavoritePlace(origin),
                                  ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  constraints: const BoxConstraints(
                                    minWidth: 32,
                                    minHeight: 32,
                                  ),
                                  padding: EdgeInsets.zero,
                                  tooltip: '使用目前 GPS 位置',
                                  onPressed: controller.isLocatingGps
                                      ? null
                                      : widget.onUseGps,
                                  icon: controller.isLocatingGps
                                      ? const SizedBox(
                                          width: 15,
                                          height: 15,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : Icon(
                                          Icons.my_location,
                                          size: 17,
                                          color: colorScheme.primary,
                                        ),
                                ),
                              ],
                            ),
                    ),
                    const Divider(height: 6),
                    // Destination row — turns into inline input box when searching destination
                    SizedBox(
                      height: 44,
                      child: editingDest
                          ? _buildInlineFieldInput(context, isOrigin: false)
                          : Row(
                              children: [
                                Expanded(
                                  child: PlannerPlaceTile(
                                    label: '目的地',
                                    place: dest,
                                    onTap: () => _openInlineSearch(
                                        _ActiveSearchField.dest),
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  constraints: const BoxConstraints(
                                    minWidth: 30,
                                    minHeight: 30,
                                  ),
                                  padding: EdgeInsets.zero,
                                  tooltip:
                                      destFav ? '取消收藏目的地' : '收藏此目的地',
                                  icon: Icon(
                                    destFav ? Icons.star : Icons.star_border,
                                    size: 17,
                                    color: destFav
                                        ? Colors.amber.shade700
                                        : colorScheme.onSurfaceVariant,
                                  ),
                                  onPressed: () =>
                                      prefs.toggleFavoritePlace(dest),
                                ),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
              if (_activeField == _ActiveSearchField.none) ...[
                const SizedBox(width: 4),
                IconButton(
                  onPressed: widget.onSwapPlaces ?? controller.swapPlaces,
                  tooltip: '互換起點與目的地',
                  style: IconButton.styleFrom(
                    backgroundColor: colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.7),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  icon: const Icon(Icons.swap_vert, size: 19),
                ),
              ],
            ],
          ),

          // Autocomplete suggestions dropdown (directly below the active origin/dest field)
          if (_activeField != _ActiveSearchField.none)
            _buildInlineSuggestionsList(context, colorScheme),

          const SizedBox(height: 10),

          // Uniform compact control bar (time · payment · passenger)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _compactControlPill(
                  context,
                  icon: Icons.schedule,
                  label: controller.formatDepartureLabel(),
                  onTap: widget.onPickDepartureTime,
                ),
                const SizedBox(width: 6),
                _compactDropdownPill<PaymentMethod>(
                  context,
                  value: controller.paymentMethod,
                  items: PaymentMethod.values
                      .map((p) => DropdownMenuItem(
                            value: p,
                            child: Text(
                              p.shortLabel,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) controller.setPaymentMethod(v);
                  },
                ),
                const SizedBox(width: 6),
                _compactDropdownPill<PassengerType>(
                  context,
                  value: controller.passengerType,
                  items: PassengerType.values
                      .map((t) => DropdownMenuItem(
                            value: t,
                            child: Text(
                              t.label,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) controller.setPassengerType(v);
                  },
                ),
              ],
            ),
          ),
          if (controller.passengerType == PassengerType.elderly &&
              controller.paymentMethod != PaymentMethod.octopus)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Icon(
                    Icons.info_outline,
                    size: 13,
                    color: Color(0xFFB45309),
                  ),
                  SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      '兩蚊兩折只適用於樂悠咭/殘疾人士八達通',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFB45309),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 8),

          // Collapsible Advanced Filters toggle
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: controller.toggleAdvancedFilters,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: controller.showAdvancedFilters
                    ? colorScheme.primary.withValues(alpha: 0.1)
                    : colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: controller.showAdvancedFilters
                      ? colorScheme.primary.withValues(alpha: 0.4)
                      : colorScheme.outlineVariant,
                  width: 0.8,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.tune, size: 13, color: colorScheme.primary),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      '篩選條件 ${controller.showAdvancedFilters ? "▴" : "▾"} · ${controller.advancedFilterSummary()}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Collapsible Advanced Filters (slider + unified mode chips: 全部 / 巴士 / 港鐵 / 小巴 / 輕鐵 / 天星小輪 / 渡輪)
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: !controller.showAdvancedFilters
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.directions_walk,
                              size: 15,
                              color: colorScheme.primary,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              '步行範圍：${controller.searchRadiusMeters.round()}m',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Expanded(
                              child: Slider(
                                value: controller.searchRadiusMeters
                                    .clamp(150, 1000),
                                min: 150,
                                max: 1000,
                                divisions: 17,
                                label:
                                    '${controller.searchRadiusMeters.round()}m',
                                onChanged: controller.setSearchRadius,
                              ),
                            ),
                          ],
                        ),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            FilterChip(
                              label: const Text(
                                '全部',
                                style: TextStyle(fontSize: 11.5),
                              ),
                              selected: controller.allModesEnabled,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) {
                                if (widget.onToggleAllModes != null) {
                                  widget.onToggleAllModes!();
                                } else {
                                  controller.toggleAllModes();
                                }
                              },
                            ),
                            FilterChip(
                              label: const Text(
                                '巴士',
                                style: TextStyle(fontSize: 11.5),
                              ),
                              selected: controller.busModesEnabled,
                              visualDensity: VisualDensity.compact,
                              onSelected: (val) {
                                if (widget.onToggleBusModes != null) {
                                  widget.onToggleBusModes!(val);
                                } else {
                                  controller.toggleBusModes(val);
                                }
                              },
                            ),
                            FilterChip(
                              label: const Text(
                                '港鐵',
                                style: TextStyle(fontSize: 11.5),
                              ),
                              selected: controller.mtrModesEnabled,
                              visualDensity: VisualDensity.compact,
                              onSelected: (val) {
                                if (widget.onToggleMtrModes != null) {
                                  widget.onToggleMtrModes!(val);
                                } else {
                                  controller.toggleMtrModes(val);
                                }
                              },
                            ),
                            for (final m in kNonBusFilterModes)
                              FilterChip(
                                label: Text(
                                  m.label,
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                                selected: controller.enabledModes.contains(m),
                                visualDensity: VisualDensity.compact,
                                onSelected: (val) =>
                                    widget.onToggleMode(m, val),
                              ),
                            FilterChip(
                              label: const Text(
                                '渡輪',
                                style: TextStyle(fontSize: 11.5),
                              ),
                              selected: controller.ferryModesEnabled,
                              visualDensity: VisualDensity.compact,
                              onSelected: (val) {
                                if (widget.onToggleFerryModes != null) {
                                  widget.onToggleFerryModes!(val);
                                } else {
                                  controller.toggleFerryModes(val);
                                }
                              },
                            ),
                            if (prefs.badWeatherMode)
                              Chip(
                                avatar: const Icon(
                                  Icons.thunderstorm_outlined,
                                  size: 14,
                                ),
                                label: Text(
                                  AppStrings.autoBadWeatherBanner(
                                    AutoEnvironmentService
                                        .instance
                                        .activeWeatherWarningSummary,
                                  ),
                                  style: const TextStyle(fontSize: 11),
                                ),
                                visualDensity: VisualDensity.compact,
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
          ),

          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: controller.isPlanning ? null : widget.onPlanRoutes,
              child: controller.isPlanning
                  ? const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        ),
                        SizedBox(width: 8),
                        Text(
                          '搜尋路線中...',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ],
                    )
                  : Text(
                      controller.hasSearched ? '更新路線及班次' : '搜尋路線',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14.5,
                      ),
                    ),
            ),
          ),
        ],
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
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: suggestions.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, idx) {
                    final p = suggestions[idx];
                    final color = _colorForPlace(p);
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
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _compactControlPill(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 9),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: colorScheme.outlineVariant, width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: colorScheme.onSurfaceVariant),
            const SizedBox(width: 5),
            Text(
              label,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ],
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
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colorScheme.outlineVariant, width: 0.8),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isDense: true,
          icon: Icon(
            Icons.keyboard_arrow_down,
            size: 16,
            color: colorScheme.onSurfaceVariant,
          ),
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
  }
}

class PlannerPlaceTile extends StatelessWidget {
  final String label;
  final TransitPlace place;
  final VoidCallback onTap;

  const PlannerPlaceTile({
    super.key,
    required this.label,
    required this.place,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 10,
                      color: colorScheme.onSurfaceVariant,
                      height: 1.15,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    place.nameZh,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right,
              size: 17,
              color: colorScheme.onSurfaceVariant,
            ),
          ],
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
