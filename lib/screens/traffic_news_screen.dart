import 'dart:async';
import 'package:flutter/material.dart';
import '../services/traffic_news_service.dart';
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

  Color _statusColor(String code) {
    switch (code) {
      case '1':
        return const Color(0xFFDC2626);
      case '2':
        return const Color(0xFFEA580C);
      case '3':
        return const Color(0xFF2563EB);
      case '4':
        return const Color(0xFF059669);
      default:
        return Colors.blueGrey;
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _filterCtrl.text.trim().toLowerCase();
    final baseList = _result?.allActive ?? const <TrafficNewsItem>[];

    final visible = q.isEmpty
        ? baseList
        : baseList
            .where((item) =>
                item.chinText.toLowerCase().contains(q) ||
                item.engText.toLowerCase().contains(q))
            .toList();

    return RefreshIndicator(
      onRefresh: () => _fetchNews(forceRefresh: true),
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          14,
          14,
          14,
          14 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          MtrStatusPanel(
            newsItems: baseList,
            loading: _loading,
            onRefresh: () => _fetchNews(forceRefresh: true),
          ),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '運輸署特別交通消息（${baseList.length} 則）',
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                    Text(
                      '來源：運輸署實時交通資訊',
                      style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton.filledTonal(
                tooltip: '更新特別交通消息',
                onPressed: _loading ? null : () => _fetchNews(forceRefresh: true),
                icon: _loading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
              ),
            ],
          ),
          const SizedBox(height: 10),

          TextField(
            controller: _filterCtrl,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: '篩選道路、隧道或路線關鍵字（例如：屯門公路、紅隧、港鐵）',
              prefixIcon: const Icon(Icons.filter_list, size: 18),
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),

          if (_result != null)
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 8),
              child: Text(
                '更新時間 (香港時間)：${_result!.fetchedAtHk.year}/${_result!.fetchedAtHk.month.toString().padLeft(2, "0")}/${_result!.fetchedAtHk.day.toString().padLeft(2, "0")} ${_result!.fetchedAtHk.hour.toString().padLeft(2, "0")}:${_result!.fetchedAtHk.minute.toString().padLeft(2, "0")}',
                style: const TextStyle(fontSize: 11, color: Colors.grey),
                textAlign: TextAlign.right,
              ),
            ),

          if (_loading && _result == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_result?.error != null)
            Card(
              color: Colors.red.withValues(alpha: 0.08),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(_result!.error!, style: const TextStyle(color: Colors.red)),
              ),
            )
          else if (visible.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 36, horizontal: 16),
              child: Column(
                children: [
                  Icon(Icons.check_circle_outline, size: 44, color: Color(0xFF059669)),
                  SizedBox(height: 10),
                  Text(
                    '暫無符合條件的運輸署特別交通消息',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            )
          else
            ...visible.map((item) {
              final sColor = _statusColor(item.statusCode);
              final isExpanded = _expandedNewsIds.contains(item.msgId);
              const bodyStyle = TextStyle(fontSize: 13, height: 1.45);

              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: sColor.withValues(alpha: 0.4)),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: sColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              item.statusLabel,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: sColor,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            item.ageText,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: item.isTodayWithin4Hours ? sColor : Colors.grey,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            item.rawDate,
                            style: const TextStyle(fontSize: 10, color: Colors.grey),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final tp = TextPainter(
                            text: TextSpan(text: item.chinText, style: bodyStyle),
                            maxLines: 4,
                            textDirection: TextDirection.ltr,
                            textScaler: MediaQuery.textScalerOf(context),
                          )..layout(maxWidth: constraints.maxWidth);
                          final exceeds4Lines = tp.didExceedMaxLines;

                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.chinText,
                                style: bodyStyle,
                                maxLines: isExpanded ? null : 4,
                                overflow: isExpanded
                                    ? TextOverflow.visible
                                    : TextOverflow.ellipsis,
                              ),
                              if (exceeds4Lines) ...[
                                const SizedBox(height: 4),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    TextButton(
                                      onPressed: () {
                                        setState(() {
                                          if (isExpanded) {
                                            _expandedNewsIds.remove(item.msgId);
                                          } else {
                                            _expandedNewsIds.add(item.msgId);
                                          }
                                        });
                                      },
                                      style: TextButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(horizontal: 6),
                                      ),
                                      child: Text(
                                        isExpanded ? '收起 ▴' : '展開全文 ▾',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }
}
