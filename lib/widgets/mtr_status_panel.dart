import 'package:flutter/material.dart';
import '../l10n/app_strings.dart';
import '../models/transit_models.dart';
import '../services/mtr_status_service.dart';
import '../services/traffic_news_service.dart';
import '../theme/app_tokens.dart';

/// Displays live service status and official regular first/last train windows
/// across all 10 MTR lines.
class MtrStatusPanel extends StatefulWidget {
  final List<TrafficNewsItem> newsItems;
  final VoidCallback? onRefresh;
  final bool loading;
  final String? updatedAtLabel;

  const MtrStatusPanel({
    super.key,
    required this.newsItems,
    this.onRefresh,
    this.loading = false,
    this.updatedAtLabel,
  });

  @override
  State<MtrStatusPanel> createState() => _MtrStatusPanelState();
}

class _MtrStatusPanelState extends State<MtrStatusPanel> {
  final Set<String> _expandedLines = {};
  String _selectedWindowLineCode = 'KTL';

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final reports = MtrStatusService.evaluate(newsItems: widget.newsItems);
    final alertReports =
        reports.where((r) => r.state == MtrLineServiceState.alert).toList();
    final normalReports =
        reports.where((r) => r.state != MtrLineServiceState.alert).toList();
    final selectedReport = reports.firstWhere(
      (r) => r.line.code == _selectedWindowLineCode,
      orElse: () => reports.first,
    );
    final selectedLine = selectedReport.line;
    final selectedColor = AppTokens.mtrLineColor(selectedLine.code);
    final selectedOnColor = AppTokens.mtrLineOnColor(selectedLine.code);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text(
                AppStrings.mtrServiceStatusTitle,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: t.muted,
                ),
              ),
            ),
            Text(
              widget.updatedAtLabel ?? '資料更新：${MtrStatusService.updatedAt}',
              style: TextStyle(
                fontSize: 12,
                color: t.muted,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            color: t.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: t.border, width: 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < alertReports.length; i++) ...[
                if (i > 0) Divider(height: 1, thickness: 1, color: t.divider),
                _AlertLineRow(
                  report: alertReports[i],
                  tokens: t,
                  expanded:
                      _expandedLines.contains(alertReports[i].line.code),
                  onToggle: () {
                    final code = alertReports[i].line.code;
                    setState(() {
                      if (_expandedLines.contains(code)) {
                        _expandedLines.remove(code);
                      } else {
                        _expandedLines.add(code);
                      }
                    });
                  },
                ),
              ],
              if (alertReports.isNotEmpty)
                Divider(height: 1, thickness: 1, color: t.divider),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(
                  children: [
                    Flexible(
                      flex: 0,
                      child: Wrap(
                        spacing: 3,
                        runSpacing: 3,
                        children: [
                          for (final rep in normalReports)
                            Tooltip(
                              message: rep.line.nameZh,
                              child: Container(
                                width: 10,
                                height: 18,
                                decoration: BoxDecoration(
                                  color: AppTokens.mtrLineColor(rep.line.code),
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text.rich(
                        TextSpan(
                          text: alertReports.isNotEmpty ? '其餘路綫 ' : '全部路綫 ',
                          style: TextStyle(
                            fontSize: 14,
                            color: t.ink,
                          ),
                          children: [
                            TextSpan(
                              text: '列車服務正常',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: t.positive,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Text(
          AppStrings.mtrFirstLastTrainLabel,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: t.muted,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            color: t.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: t.border, width: 1),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: selectedColor,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      selectedLine.nameZh,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: selectedOnColor,
                      ),
                    ),
                  ),
                  const Spacer(),
                  PopupMenuButton<String>(
                    tooltip: '選擇港鐵路綫',
                    initialValue: selectedLine.code,
                    onSelected: (code) {
                      setState(() => _selectedWindowLineCode = code);
                    },
                    itemBuilder: (_) => [
                      for (final rep in reports)
                        PopupMenuItem<String>(
                          value: rep.line.code,
                          child: Row(
                            children: [
                              Container(
                                width: 10,
                                height: 14,
                                decoration: BoxDecoration(
                                  color: AppTokens.mtrLineColor(rep.line.code),
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(rep.line.nameZh),
                            ],
                          ),
                        ),
                    ],
                    child: Container(
                      height: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: t.surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: t.borderStrong, width: 1),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '轉換路綫',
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
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '方向',
                      style: TextStyle(fontSize: 12, color: t.muted),
                    ),
                  ),
                  SizedBox(
                    width: 60,
                    child: Text(
                      '頭班',
                      style: TextStyle(fontSize: 12, color: t.muted),
                    ),
                  ),
                  SizedBox(
                    width: 60,
                    child: Text(
                      '尾班',
                      style: TextStyle(fontSize: 12, color: t.muted),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              _TrainWindowRow(
                direction: selectedLine.upWindow.directionZh,
                firstTrain: selectedLine.upWindow.firstTrain,
                lastTrain: selectedLine.upWindow.lastTrain,
                tokens: t,
              ),
              const SizedBox(height: 6),
              _TrainWindowRow(
                direction: selectedLine.downWindow.directionZh,
                firstTrain: selectedLine.downWindow.firstTrain,
                lastTrain: selectedLine.downWindow.lastTrain,
                tokens: t,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AlertLineRow extends StatelessWidget {
  const _AlertLineRow({
    required this.report,
    required this.tokens,
    required this.expanded,
    required this.onToggle,
  });

  final MtrLineStatusReport report;
  final AppPaletteTokens tokens;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final line = report.line;
    final lineColor = AppTokens.mtrLineColor(line.code);
    return InkWell(
      onTap: onToggle,
      child: Container(
        color: tokens.warnBg,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IntrinsicHeight(
              child: Row(
                children: [
                  Container(
                    width: 6,
                    decoration: BoxDecoration(
                      color: lineColor,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          line.nameZh,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: tokens.ink,
                          ),
                        ),
                        Text(
                          report.state.label,
                          style: TextStyle(
                            fontSize: 13,
                            color: tokens.warnInk,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        expanded ? '收起' : '詳情',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: tokens.warnInk,
                        ),
                      ),
                      Icon(
                        expanded
                            ? Icons.expand_less
                            : Icons.chevron_right,
                        size: 16,
                        color: tokens.warnInk,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (expanded && report.alerts.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final alert in report.alerts) ...[
                Padding(
                  padding: const EdgeInsets.only(left: 16, bottom: 4),
                  child: Text(
                    '• ${alert.chinText}',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.45,
                      color: tokens.warnInk,
                    ),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _TrainWindowRow extends StatelessWidget {
  const _TrainWindowRow({
    required this.direction,
    required this.firstTrain,
    required this.lastTrain,
    required this.tokens,
  });

  final String direction;
  final String firstTrain;
  final String lastTrain;
  final AppPaletteTokens tokens;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Expanded(
          child: Text(
            direction,
            style: TextStyle(
              fontSize: 15,
              color: tokens.ink,
            ),
          ),
        ),
        SizedBox(
          width: 60,
          child: Text(
            firstTrain,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: tokens.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        SizedBox(
          width: 60,
          child: Text(
            lastTrain,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w900,
              color: tokens.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}
