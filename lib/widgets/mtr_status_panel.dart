import 'package:flutter/material.dart';
import '../l10n/app_strings.dart';
import '../models/transit_models.dart';
import '../services/mtr_status_service.dart';
import '../services/traffic_news_service.dart';

/// Displays live service status and official regular first/last train windows
/// across all 10 MTR lines.
class MtrStatusPanel extends StatefulWidget {
  final List<TrafficNewsItem> newsItems;
  final VoidCallback? onRefresh;
  final bool loading;

  const MtrStatusPanel({
    super.key,
    required this.newsItems,
    this.onRefresh,
    this.loading = false,
  });

  @override
  State<MtrStatusPanel> createState() => _MtrStatusPanelState();
}

class _MtrStatusPanelState extends State<MtrStatusPanel> {
  final Set<String> _expandedLines = {};

  Color _stateBadgeColor(MtrLineServiceState state) {
    switch (state) {
      case MtrLineServiceState.normal:
        return const Color(0xFF059669);
      case MtrLineServiceState.alert:
        return const Color(0xFFDC2626);
      case MtrLineServiceState.closed:
        return const Color(0xFF64748B);
    }
  }

  IconData _stateIcon(MtrLineServiceState state) {
    switch (state) {
      case MtrLineServiceState.normal:
        return Icons.check_circle_outline;
      case MtrLineServiceState.alert:
        return Icons.warning_amber_rounded;
      case MtrLineServiceState.closed:
        return Icons.nightlight_round;
    }
  }

  @override
  Widget build(BuildContext context) {
    final reports = MtrStatusService.evaluate(newsItems: widget.newsItems);
    final alertReports =
        reports.where((r) => r.state == MtrLineServiceState.alert).toList();
    final alertCount = alertReports.length;
    final cs = Theme.of(context).colorScheme;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.6)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.subway_outlined, size: 19),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    AppStrings.mtrServiceStatusTitle,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: (alertCount > 0
                            ? const Color(0xFFDC2626)
                            : const Color(0xFF059669))
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    alertCount > 0
                        ? AppStrings.mtrServiceAlert
                        : AppStrings.mtrServiceNormal,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: alertCount > 0
                          ? const Color(0xFFDC2626)
                          : const Color(0xFF059669),
                    ),
                  ),
                ),
                if (widget.onRefresh != null) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: AppStrings.mtrStatusRefresh,
                    onPressed: widget.loading ? null : widget.onRefresh,
                    icon: const Icon(Icons.refresh, size: 18),
                  ),
                ],
              ],
            ),
            if (alertReports.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: alertReports.map((rep) {
                  final line = rep.line;
                  final lineColor = TransportModeX.mtrLineColor(line.code);
                  final textColor = TransportModeX.mtrLineTextColor(line.code);
                  final badgeColor = _stateBadgeColor(rep.state);
                  final isExpanded = _expandedLines.contains(line.code);
                  return InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () {
                      setState(() {
                        if (isExpanded) {
                          _expandedLines.remove(line.code);
                        } else {
                          _expandedLines.add(line.code);
                        }
                      });
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: isExpanded
                            ? lineColor.withValues(alpha: 0.15)
                            : cs.surfaceContainerHighest.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: isExpanded
                              ? lineColor
                              : cs.outlineVariant.withValues(alpha: 0.5),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: lineColor,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              line.nameZh,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: textColor,
                              ),
                            ),
                          ),
                          const SizedBox(width: 5),
                          Icon(
                            _stateIcon(rep.state),
                            size: 13.5,
                            color: badgeColor,
                          ),
                        ],
                      ),
                    ),
                  );
                }).toList(),
              ),
              for (final rep in alertReports) ...[
                const Divider(height: 14),
                _buildLineDetail(context, rep),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildLineDetail(BuildContext context, MtrLineStatusReport rep) {
    final line = rep.line;
    final badgeColor = _stateBadgeColor(rep.state);
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              '${line.nameZh} (${line.code})',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              rep.state.label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: badgeColor,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '${AppStrings.mtrFirstLastTrainLabel}：'
          '${line.upWindow.directionZh} ${line.upWindow.firstTrain}–${line.upWindow.lastTrain} ｜ '
          '${line.downWindow.directionZh} ${line.downWindow.firstTrain}–${line.downWindow.lastTrain}',
          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 2),
        Text(
          '資料更新日期：${MtrStatusService.updatedAt}',
          style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
        ),
        for (final alert in rep.alerts) ...[
          const SizedBox(height: 4),
          Text(
            '• ${alert.chinText}',
            style: const TextStyle(
              fontSize: 11.5,
              color: Color(0xFFB91C1C),
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ],
    );
  }
}
