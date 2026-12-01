import 'dart:async';
import 'package:flutter/material.dart';
import '../services/traffic_news_service.dart';
import '../theme/app_tokens.dart';
import '../widgets/mtr_status_panel.dart';

class TrafficNewsTab extends StatefulWidget {
  static const Duration autoRefreshInterval = Duration(minutes: 30);

  final bool isVisible;
  final VoidCallback? onFetchTriggered;

  const TrafficNewsTab({
    super.key,
    this.isVisible = true,
    this.onFetchTriggered,
  });

  @override
  State<TrafficNewsTab> createState() => _TrafficNewsTabState();
}

class _TrafficNewsTabState extends State<TrafficNewsTab>
    with WidgetsBindingObserver {
  TrafficNewsFetchResult? _result;
  bool _loading = false;
  bool _isAppResumed = true;
  bool _sortBySeverity = false;
  Timer? _autoRefreshTimer;
  final TextEditingController _filterCtrl = TextEditingController();
  final Set<String> _expandedNewsIds = {};

  void _startAutoRefresh() {
    _autoRefreshTimer?.cancel();
    _autoRefreshTimer = null;
    if (!mounted || !widget.isVisible || !_isAppResumed) return;
    _autoRefreshTimer = Timer.periodic(TrafficNewsTab.autoRefreshInterval, (_) {
      _fetchNews(forceRefresh: true);
    });
  }

  void _pauseAutoRefresh() {
    _autoRefreshTimer?.cancel();
    _autoRefreshTimer = null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.isVisible && _isAppResumed) {
      _fetchNews(forceRefresh: false);
      _startAutoRefresh();
    }
  }

  @override
  void didUpdateWidget(covariant TrafficNewsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isVisible != widget.isVisible) {
      if (!widget.isVisible) {
        _pauseAutoRefresh();
      } else if (_isAppResumed) {
        _fetchNews(forceRefresh: false);
        _startAutoRefresh();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed == _isAppResumed) return;
    _isAppResumed = resumed;
    if (!_isAppResumed) {
      _pauseAutoRefresh();
    } else if (widget.isVisible) {
      _fetchNews(forceRefresh: true);
      _startAutoRefresh();
    }
  }

  @override
  void dispose() {
    _pauseAutoRefresh();
    WidgetsBinding.instance.removeObserver(this);
    _filterCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetchNews({bool forceRefresh = true}) async {
    if (_loading || !widget.isVisible || !_isAppResumed) return;
    widget.onFetchTriggered?.call();
    setState(() => _loading = true);
    final res = await TrafficNewsService.fetchSpecialTrafficNews(
      forceRefresh: forceRefresh,
    );
    if (!mounted) return;
    setState(() {
      _result = res;
      _loading = false;
    });
  }

  (Color bg, Color fg) _statusColors(AppPaletteTokens t, String code) {
    switch (code) {
      case '1':
        return (t.danger.withValues(alpha: 0.12), t.danger);
      case '2':
        return (t.warnBg, t.warnInk);
      case '3':
        return (t.infoBg, t.infoInk);
      case '4':
        return (t.positiveBg, t.positive);
      default:
        return (t.surfaceHigh, t.muted);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final q = _filterCtrl.text.trim().toLowerCase();
    final baseList = _result?.allActive ?? const <TrafficNewsItem>[];

    final filtered = q.isEmpty
        ? List<TrafficNewsItem>.from(baseList)
        : baseList
            .where((item) =>
                item.chinText.toLowerCase().contains(q) ||
                item.engText.toLowerCase().contains(q))
            .toList();

    if (_sortBySeverity) {
      filtered.sort((a, b) => a.statusCode.compareTo(b.statusCode));
    }

    final updatedLabel = _result != null
        ? '更新於 ${_result!.fetchedAtHk.hour.toString().padLeft(2, "0")}:${_result!.fetchedAtHk.minute.toString().padLeft(2, "0")}'
        : null;

    return ColoredBox(
      color: t.canvas,
      child: Column(
        children: [
          Container(
            decoration: BoxDecoration(
              color: t.surface,
              border: Border(
                bottom: BorderSide(color: t.border, width: 1),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '消息',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w900,
                      color: t.ink,
                    ),
                  ),
                ),
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: _loading ? null : () => _fetchNews(forceRefresh: true),
                  child: Container(
                    height: 40,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: t.surface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: t.borderStrong, width: 1),
                    ),
                    alignment: Alignment.center,
                    child: _loading
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(
                            '更新',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: t.ink,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _fetchNews(forceRefresh: true),
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  16,
                  16,
                  110 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  MtrStatusPanel(
                    newsItems: baseList,
                    loading: _loading,
                    updatedAtLabel: updatedLabel,
                    onRefresh: () => _fetchNews(forceRefresh: true),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '運輸署特別交通消息（${baseList.length} 則）',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: t.muted,
                          ),
                        ),
                      ),
                      PopupMenuButton<bool>(
                        initialValue: _sortBySeverity,
                        onSelected: (v) =>
                            setState(() => _sortBySeverity = v),
                        itemBuilder: (_) => const [
                          PopupMenuItem<bool>(
                            value: false,
                            child: Text('最近優先'),
                          ),
                          PopupMenuItem<bool>(
                            value: true,
                            child: Text('重要優先'),
                          ),
                        ],
                        child: Container(
                          height: 32,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            color: t.surface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: t.borderStrong, width: 1),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _sortBySeverity ? '重要優先' : '最近優先',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: t.ink,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                Icons.expand_more,
                                size: 16,
                                color: t.ink,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _filterCtrl,
                    onChanged: (_) => setState(() {}),
                    style: TextStyle(fontSize: 14, color: t.ink),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: t.surface,
                      hintText: '篩選道路、隧道或路線關鍵字（例如：屯門公路、紅隧、港鐵）',
                      hintStyle: TextStyle(fontSize: 13, color: t.muted),
                      prefixIcon: Icon(
                        Icons.filter_list,
                        size: 18,
                        color: t.muted,
                      ),
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: t.border, width: 1),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: t.border, width: 1),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (_loading && _result == null)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 40),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (_result?.error != null)
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: t.danger.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: t.danger.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Text(
                        _result!.error!,
                        style: TextStyle(color: t.danger, fontSize: 14),
                      ),
                    )
                  else if (filtered.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 36,
                        horizontal: 16,
                      ),
                      child: Column(
                        children: [
                          Icon(
                            Icons.check_circle_outline,
                            size: 44,
                            color: t.positive,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '暫無符合條件的運輸署特別交通消息',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                              color: t.ink,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    )
                  else
                    ...filtered.map((item) {
                      final (badgeBg, badgeFg) =
                          _statusColors(t, item.statusCode);
                      final isExpanded = _expandedNewsIds.contains(item.msgId);
                      final bodyStyle = TextStyle(
                        fontSize: 14.5,
                        height: 1.5,
                        color: t.ink,
                      );

                      return Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: t.surface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: t.border, width: 1),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                if (item.isTodayWithin4Hours) ...[
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: t.danger.withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      '新',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: t.danger,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: badgeBg,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    item.statusLabel,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: badgeFg,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    item.ageText,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: t.muted,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                Text(
                                  item.rawDate,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: t.muted,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            LayoutBuilder(
                              builder: (context, constraints) {
                                final tp = TextPainter(
                                  text: TextSpan(
                                    text: item.chinText,
                                    style: bodyStyle,
                                  ),
                                  maxLines: 3,
                                  textDirection: TextDirection.ltr,
                                  textScaler: MediaQuery.textScalerOf(context),
                                )..layout(maxWidth: constraints.maxWidth);
                                final exceedsLines = tp.didExceedMaxLines;

                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      item.chinText,
                                      style: bodyStyle,
                                      maxLines: isExpanded ? null : 3,
                                      overflow: isExpanded
                                          ? TextOverflow.visible
                                          : TextOverflow.ellipsis,
                                    ),
                                    if (exceedsLines) ...[
                                      const SizedBox(height: 4),
                                      InkWell(
                                        borderRadius: BorderRadius.circular(8),
                                        onTap: () {
                                          setState(() {
                                            if (isExpanded) {
                                              _expandedNewsIds
                                                  .remove(item.msgId);
                                            } else {
                                              _expandedNewsIds.add(item.msgId);
                                            }
                                          });
                                        },
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 6,
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                isExpanded ? '收起' : '展開全文',
                                                style: TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w700,
                                                  color: t.brand,
                                                ),
                                              ),
                                              const SizedBox(width: 2),
                                              Icon(
                                                isExpanded
                                                    ? Icons.expand_less
                                                    : Icons.expand_more,
                                                size: 16,
                                                color: t.brand,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                );
                              },
                            ),
                          ],
                        ),
                      );
                    }),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
