import '../models/transit_models.dart';
import 'bbi_rule_engine.dart';

/// A deduplicated BBI partner route entry for display in the route search BBI bar.
class RouteBbiTarget {
  final String routeNo;
  final TransportMode mode;

  const RouteBbiTarget({
    required this.routeNo,
    required this.mode,
  });
}

/// A discount-type group of BBI partner routes (e.g. 次程減 $4.2, 次程免費).
class RouteBbiGroup {
  final String label;
  final int sortRank;
  final List<RouteBbiTarget> targets;

  const RouteBbiGroup({
    required this.label,
    required this.sortRank,
    required this.targets,
  });
}

/// Parses a single `kmbBbi` rule code as documented in `TransitDatabase.kmbBbi`:
/// - `'F'`     -> 次程免費
/// - `'D4.2'`  -> 次程減 $4.2
/// - `'T23.4'` -> 兩程合共 $23.4
/// - `'P5.0'`  -> 次程付 $5.0 (or 次程免費 if <= 0.05)
///
/// Returns null for unrecognized or malformed codes.
(String label, int sortRank)? parseKmbBbiCode(String rawCode) {
  final code = rawCode.trim();
  if (code.isEmpty) return null;
  if (code == 'F') return ('次程免費', 0);

  final prefix = code[0];
  final amount = double.tryParse(code.substring(1));
  if (amount == null || amount.isNaN || amount.isInfinite || amount < 0) {
    return null;
  }

  switch (prefix) {
    case 'D':
      return ('次程減 \$${amount.toStringAsFixed(1)}', 1);
    case 'T':
      return ('兩程合共 \$${amount.toStringAsFixed(1)}', 2);
    case 'P':
      if (amount <= 0.05) return ('次程免費', 0);
      return ('次程付 \$${amount.toStringAsFixed(1)}', 3);
    default:
      return null;
  }
}

/// Pure function that returns grouped, deduplicated BBI targets for [routeIdx]
/// from a `kmbBbi` map (`routeIdx1 -> { routeIdx2: code }`) and [routes] list.
List<RouteBbiGroup> groupKmbBbiTargets(
  int routeIdx,
  Map<int, Map<int, String>> kmbBbi,
  List<DbRoute> routes,
) {
  final partners = kmbBbi[routeIdx];
  if (partners == null || partners.isEmpty) return const [];

  final grouped = <String, ({int sortRank, Map<String, RouteBbiTarget> byRouteNo})>{};
  for (final entry in partners.entries) {
    final targetIdx = entry.key;
    if (targetIdx < 0 || targetIdx >= routes.length) continue;
    final parsed = parseKmbBbiCode(entry.value);
    if (parsed == null) continue;
    final (label, sortRank) = parsed;
    final targetRoute = routes[targetIdx];
    final bucket = grouped.putIfAbsent(
      label,
      () => (sortRank: sortRank, byRouteNo: <String, RouteBbiTarget>{}),
    );
    bucket.byRouteNo.putIfAbsent(
      targetRoute.routeNo,
      () => RouteBbiTarget(routeNo: targetRoute.routeNo, mode: targetRoute.mode),
    );
  }

  final out = <RouteBbiGroup>[
    for (final entry in grouped.entries)
      RouteBbiGroup(
        label: entry.key,
        sortRank: entry.value.sortRank,
        targets: entry.value.byRouteNo.values.toList()
          ..sort((a, b) => a.routeNo.compareTo(b.routeNo)),
      ),
  ]..sort((a, b) {
      final c = a.sortRank.compareTo(b.sortRank);
      if (c != 0) return c;
      return a.label.compareTo(b.label);
    });

  return out;
}

/// Groups [RouteBbiDisplayItem] records from `BbiRuleEngine.getInterchangeInfoForRoute`
/// by their existing `leg2FareLabel`, deduplicating partner route numbers per group.
List<RouteBbiGroup> groupBbiDisplayItems(List<RouteBbiDisplayItem> items) {
  if (items.isEmpty) return const [];
  final grouped = <String, ({int sortRank, Map<String, RouteBbiTarget> byRouteNo})>{};
  for (final item in items) {
    final label = item.leg2FareLabel.trim();
    if (label.isEmpty) continue;
    final bucket = grouped.putIfAbsent(
      label,
      () => (sortRank: item.sortRank, byRouteNo: <String, RouteBbiTarget>{}),
    );
    bucket.byRouteNo.putIfAbsent(
      item.partnerRouteNo,
      () => RouteBbiTarget(
        routeNo: item.partnerRouteNo,
        mode: item.partnerMode ?? TransportMode.kmb,
      ),
    );
  }

  final out = <RouteBbiGroup>[
    for (final entry in grouped.entries)
      RouteBbiGroup(
        label: entry.key,
        sortRank: entry.value.sortRank,
        targets: entry.value.byRouteNo.values.toList()
          ..sort((a, b) => a.routeNo.compareTo(b.routeNo)),
      ),
  ]..sort((a, b) {
      final c = a.sortRank.compareTo(b.sortRank);
      if (c != 0) return c;
      return a.label.compareTo(b.label);
    });

  return out;
}

/// Counts distinct partner route numbers across all [groups].
int countDistinctBbiRoutes(List<RouteBbiGroup> groups) {
  final seen = <String>{};
  for (final g in groups) {
    for (final t in g.targets) {
      seen.add(t.routeNo);
    }
  }
  return seen.length;
}

/// Converts `kmbBbi[routeIdx]` partner codes into [RouteBbiDisplayItem] entries
/// as a fallback when [BbiRuleEngine.getInterchangeInfoForRoute] returns empty.
List<RouteBbiDisplayItem> kmbBbiToDisplayItems(
  int routeIdx,
  Map<int, Map<int, String>> kmbBbi,
  List<DbRoute> routes,
) {
  final partners = kmbBbi[routeIdx];
  if (partners == null || partners.isEmpty) return const [];

  final byKey = <String, RouteBbiDisplayItem>{};
  for (final entry in partners.entries) {
    final targetIdx = entry.key;
    if (targetIdx < 0 || targetIdx >= routes.length) continue;
    final parsed = parseKmbBbiCode(entry.value);
    if (parsed == null) continue;
    final (label, sortRank) = parsed;
    final target = routes[targetIdx];
    final dedupKey = '${target.routeNo}|${target.destZh}|$label';
    byKey.putIfAbsent(
      dedupKey,
      () => RouteBbiDisplayItem(
        partnerRouteNo: target.routeNo,
        partnerMode: target.mode,
        partnerDest: target.destZh,
        leg2FareLabel: label,
        interchangeLocation: '指定轉車站（八達通轉乘）',
        timeLimitMinutes: 0,
        sourceLabel: '九巴官方',
        partnerRouteIdx: targetIdx,
        sortRank: sortRank,
      ),
    );
  }

  final out = byKey.values.toList()
    ..sort((a, b) {
      final c1 = a.sortRank.compareTo(b.sortRank);
      if (c1 != 0) return c1;
      return a.partnerRouteNo.compareTo(b.partnerRouteNo);
    });
  return out;
}

/// Shared summary resolver (`kmbBbi` first, [BbiRuleEngine] fallback) used by RouteSearchTab.
List<RouteBbiGroup> resolveRouteBbiGroups(
  DbRoute route, {
  required Map<int, Map<int, String>> kmbBbi,
  required List<DbRoute> routes,
  BbiRuleEngine? engine,
  bool allowEngineFallback = true,
}) {
  final fromKmbMap = groupKmbBbiTargets(route.idx, kmbBbi, routes);
  if (fromKmbMap.isNotEmpty) return fromKmbMap;
  if (!allowEngineFallback) return const [];
  final engineItems = (engine ?? BbiRuleEngine.instance).getInterchangeInfoForRoute(route);
  return groupBbiDisplayItems(engineItems);
}

/// Shared detail resolver preferring rich [BbiRuleEngine] items and falling back to
/// `kmbBbi` so every route that shows the search BBI bar has detail entries too.
List<RouteBbiDisplayItem> resolveRouteBbiDetailItems(
  DbRoute route, {
  required Map<int, Map<int, String>> kmbBbi,
  required List<DbRoute> routes,
  BbiRuleEngine? engine,
}) {
  final engineItems = (engine ?? BbiRuleEngine.instance).getInterchangeInfoForRoute(route);
  if (engineItems.isNotEmpty) return engineItems;
  return kmbBbiToDisplayItems(route.idx, kmbBbi, routes);
}

