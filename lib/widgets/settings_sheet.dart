import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import '../l10n/app_strings.dart';
import '../services/app_prefs.dart';
import '../services/cache_manager.dart';
import '../services/error_diagnostics_service.dart';
import '../services/remote_data_service.dart';
import 'top_toast.dart';

String _withTimestamp(String message) {
  final now = DateTime.now();
  final hh = now.hour.toString().padLeft(2, '0');
  final mm = now.minute.toString().padLeft(2, '0');
  return '$message · $hh:$mm';
}

void showAppSettingsSheet(
  BuildContext context, {
  VoidCallback? onCacheCleared,
  Future<void> Function()? onResetPlannerInputs,
  RemoteDataService? remoteDataService,
  Future<CacheClearResult> Function()? clearCacheAction,
}) {
  bool isClearingCache = false;
  bool isResettingPlanner = false;
  bool isCheckingUpdates = false;
  String? clearCacheStatus;
  String? resetPlannerStatus;
  String? checkUpdatesStatus;
  String? diagnosticsStatus;
  showModalBottomSheet(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) {
      return StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          return AnimatedBuilder(
            animation: AppPrefs.instance,
            builder: (context, _) {
              final prefs = AppPrefs.instance;
              return SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(18, 4, 18, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        AppStrings.settingsSheetTitle,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 14),
                      const Text(
                        AppStrings.fontSizeSectionTitle,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<AppFontSize>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(
                              value: AppFontSize.small,
                              label: Text(AppStrings.fontSizeSmall),
                            ),
                            ButtonSegment(
                              value: AppFontSize.medium,
                              label: Text(AppStrings.fontSizeMedium),
                            ),
                            ButtonSegment(
                              value: AppFontSize.large,
                              label: Text(AppStrings.fontSizeLarge),
                            ),
                            ButtonSegment(
                              value: AppFontSize.extraLarge,
                              label: Text(AppStrings.fontSizeExtraLarge),
                            ),
                          ],
                          selected: {prefs.fontSize},
                          onSelectionChanged: (s) => prefs.setFontSize(s.first),
                        ),
                      ),
                      const SizedBox(height: 14),
                      const Text(
                        AppStrings.themeModeSectionTitle,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<ThemeMode>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(
                              value: ThemeMode.light,
                              label: Text(AppStrings.themeModeLight),
                            ),
                            ButtonSegment(
                              value: ThemeMode.dark,
                              label: Text(AppStrings.themeModeDark),
                            ),
                          ],
                          selected: {
                            prefs.themeMode == ThemeMode.dark
                                ? ThemeMode.dark
                                : ThemeMode.light,
                          },
                          onSelectionChanged: (s) =>
                              prefs.setThemeMode(s.first),
                        ),
                      ),
                      const SizedBox(height: 14),
                      const Divider(height: 1),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        secondary: Icon(
                          prefs.ecoDataSaver ? Icons.eco : Icons.eco_outlined,
                          color: prefs.ecoDataSaver
                              ? const Color(0xFF059669)
                              : Colors.grey,
                        ),
                        title: const Text(
                          AppStrings.ecoModeTitle,
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: const Text(
                          AppStrings.ecoModeSubtitle,
                          style: TextStyle(fontSize: 12),
                        ),
                        value: prefs.ecoDataSaver,
                        onChanged: (v) => prefs.setEcoDataSaver(v),
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        secondary: Icon(
                          prefs.avoidHighFareRoutes
                              ? Icons.savings_outlined
                              : Icons.money_off_outlined,
                          color: prefs.avoidHighFareRoutes
                              ? const Color(0xFF059669)
                              : Colors.grey,
                        ),
                        title: Text(
                          AppStrings.avoidHighFareRoutesTitle(),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          AppStrings.avoidHighFareRoutesSubtitle(
                            enabled: prefs.avoidHighFareRoutes,
                          ),
                          style: const TextStyle(fontSize: 12),
                        ),
                        value: prefs.avoidHighFareRoutes,
                        onChanged: (v) => prefs.setAvoidHighFareRoutes(v),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        enabled: !isClearingCache,
                        leading: isClearingCache
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.2,
                                ),
                              )
                            : const Icon(Icons.cleaning_services_outlined),
                        title: Text(
                          isClearingCache
                              ? AppStrings.clearingCache
                              : AppStrings.clearCacheTitle,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          clearCacheStatus ?? AppStrings.clearCacheSubtitle,
                          style: const TextStyle(fontSize: 12),
                        ),
                        trailing: const Icon(Icons.chevron_right, size: 18),
                        onTap: isClearingCache
                            ? null
                            : () async {
                                final estBytes =
                                    CacheManager.estimateTotalCacheBytes();
                                final sizeLabel =
                                    CacheManager.formatBytesHuman(estBytes);
                                final confirmed = await showDialog<bool>(
                                  context: sheetCtx,
                                  builder: (dialogCtx) => AlertDialog(
                                    title: const Text(
                                      AppStrings.clearCacheDialogTitle,
                                    ),
                                    content: Text(
                                      AppStrings.clearCacheDialogBody(
                                        sizeLabel,
                                      ),
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(dialogCtx, false),
                                        child: const Text(AppStrings.cancel),
                                      ),
                                      FilledButton(
                                        onPressed: () =>
                                            Navigator.pop(dialogCtx, true),
                                        child: const Text(
                                          AppStrings.clearCacheConfirm,
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed != true) return;

                                setSheetState(() => isClearingCache = true);
                                try {
                                  final res = await (clearCacheAction ??
                                      CacheManager.clearAll)();
                                  onCacheCleared?.call();
                                  final msg = AppStrings.clearCacheSuccess(
                                    res.formattedMb,
                                  );
                                  if (sheetCtx.mounted) {
                                    setSheetState(
                                      () => clearCacheStatus =
                                          _withTimestamp(msg),
                                    );
                                    TopToast.show(
                                      sheetCtx,
                                      msg,
                                      style: TopToastStyle.success,
                                    );
                                  }
                                } catch (e) {
                                  final msg = AppStrings.clearCacheFailure(
                                    '$e',
                                  );
                                  if (sheetCtx.mounted) {
                                    setSheetState(
                                      () => clearCacheStatus =
                                          _withTimestamp(msg),
                                    );
                                    TopToast.show(
                                      sheetCtx,
                                      msg,
                                      style: TopToastStyle.error,
                                    );
                                  }
                                } finally {
                                  if (sheetCtx.mounted) {
                                    setSheetState(
                                      () => isClearingCache = false,
                                    );
                                  }
                                }
                              },
                      ),
                      if (onResetPlannerInputs != null) ...[
                        const Divider(height: 16),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.restart_alt),
                          title: const Text('重設規劃輸入'),
                          subtitle: Text(
                            resetPlannerStatus ??
                                '將起點、目的地、出發時間、車費設定及篩選條件還原為預設值',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: isResettingPlanner
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : null,
                          onTap: isResettingPlanner
                              ? null
                              : () async {
                                  setSheetState(
                                    () => isResettingPlanner = true,
                                  );
                                  try {
                                    await onResetPlannerInputs();
                                    const msg = '已重設規劃輸入';
                                    if (sheetCtx.mounted) {
                                      setSheetState(
                                        () => resetPlannerStatus =
                                            _withTimestamp(msg),
                                      );
                                      TopToast.show(
                                        sheetCtx,
                                        msg,
                                        style: TopToastStyle.success,
                                      );
                                    }
                                  } finally {
                                    if (sheetCtx.mounted) {
                                      setSheetState(
                                        () => isResettingPlanner = false,
                                      );
                                    }
                                  }
                                },
                        ),
                        const Divider(height: 1),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.system_update_alt),
                          title: const Text(AppStrings.checkRemoteUpdatesTitle),
                          subtitle: Text(
                            checkUpdatesStatus ??
                                AppStrings.checkRemoteUpdatesSubtitle,
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: isCheckingUpdates
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : null,
                          onTap: isCheckingUpdates
                              ? null
                              : () async {
                                  setSheetState(
                                    () => isCheckingUpdates = true,
                                  );
                                  try {
                                    final svc = remoteDataService ??
                                        RemoteDataService.instance;
                                    final result =
                                        await svc.checkForUpdatesNow();
                                    final sizeSuffix = svc.lastDownloadedBytes > 0
                                        ? '（${CacheManager.formatBytesHuman(svc.lastDownloadedBytes)}）'
                                        : '';
                                    final (msg, style) = switch (result) {
                                      RemoteDataCheckResult.updated => (
                                          svc.lastUpdateIncludedBinary
                                              ? '已下載新路線資料（重啟後生效${svc.lastDownloadedBytes > 0 ? '，${CacheManager.formatBytesHuman(svc.lastDownloadedBytes)}' : ''}）'
                                              : '${AppStrings.checkRemoteUpdatesUpdated}$sizeSuffix',
                                          TopToastStyle.success,
                                        ),
                                      RemoteDataCheckResult.alreadyLatest => (
                                          AppStrings.checkRemoteUpdatesLatest,
                                          TopToastStyle.info,
                                        ),
                                      RemoteDataCheckResult.failed => (
                                          AppStrings.checkRemoteUpdatesFailed,
                                          TopToastStyle.error,
                                        ),
                                    };
                                    if (sheetCtx.mounted) {
                                      setSheetState(
                                        () => checkUpdatesStatus =
                                            _withTimestamp(msg),
                                      );
                                      TopToast.show(
                                        sheetCtx,
                                        msg,
                                        style: style,
                                      );
                                    }
                                  } finally {
                                    if (sheetCtx.mounted) {
                                      setSheetState(
                                        () => isCheckingUpdates = false,
                                      );
                                    }
                                  }
                                },
                        ),
                        const Divider(height: 1),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.bug_report_outlined),
                          title: const Text('診斷 / 上次錯誤'),
                          subtitle: Text(
                            diagnosticsStatus ?? '檢視或複製最近一次未捕捉錯誤紀錄',
                            style: const TextStyle(fontSize: 12),
                          ),
                          onTap: () async {
                            final diag = ErrorDiagnosticsService.instance;
                            final errText = await diag.readLastError();
                            final buf = StringBuffer();
                            buf.writeln(errText ?? '無錯誤紀錄');
                            final rSvc = remoteDataService ??
                                RemoteDataService.instance;
                            if (rSvc.fileStatuses.isNotEmpty) {
                              buf.writeln();
                              buf.writeln('--- 遠端資料狀態 ---');
                              for (final st in rSvc.fileStatuses.values) {
                                buf.writeln(st.toDiagnosticLine());
                              }
                            }
                            if (diag.lastSearchQuery != null) {
                              buf.writeln();
                              buf.writeln('--- 上次搜尋: "${diag.lastSearchQuery}" ---');
                              for (var i = 0; i < diag.lastSearchTopResults.length; i++) {
                                buf.writeln('${i + 1}. ${diag.lastSearchTopResults[i]}');
                              }
                            }
                            if (diag.lastFilteredOnlineQuery != null ||
                                diag.lastFilteredOnlineResults.isNotEmpty) {
                              buf.writeln();
                              final qLabel = diag.lastFilteredOnlineQuery != null
                                  ? '（"${diag.lastFilteredOnlineQuery}"）'
                                  : '';
                              buf.writeln('--- 已過濾的線上結果$qLabel ---');
                              if (diag.lastFilteredOnlineResults.isEmpty) {
                                buf.writeln('（無）');
                              } else {
                                final counts = <String, int>{};
                                for (final item in diag.lastFilteredOnlineResults) {
                                  final idx = item.lastIndexOf(' (matched: ');
                                  final name = idx >= 0 ? item.substring(0, idx) : item;
                                  counts[name] = (counts[name] ?? 0) + 1;
                                }
                                for (final entry in counts.entries) {
                                  final suffix =
                                      entry.value > 1 ? ' ×${entry.value}' : '';
                                  buf.writeln('• ${entry.key}$suffix');
                                }
                              }
                            }
                            final displayText = buf.toString().trimRight();
                            if (!sheetCtx.mounted) return;
                            await showDialog<void>(
                              context: sheetCtx,
                              builder: (dlgCtx) => AlertDialog(
                                title: const Text('診斷 / 上次錯誤'),
                                content: SingleChildScrollView(
                                  child: SelectableText(
                                    displayText,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontFamily: 'monospace',
                                    ),
                                  ),
                                ),
                                actions: [
                                  if (errText != null || diag.lastSearchQuery != null)
                                    TextButton(
                                      onPressed: () async {
                                        await Clipboard.setData(
                                          ClipboardData(text: displayText),
                                        );
                                        if (dlgCtx.mounted) {
                                          Navigator.pop(dlgCtx);
                                        }
                                        const msg = '已複製錯誤紀錄';
                                        if (sheetCtx.mounted) {
                                          setSheetState(
                                            () => diagnosticsStatus =
                                                _withTimestamp(msg),
                                          );
                                          TopToast.show(
                                            sheetCtx,
                                            msg,
                                            style: TopToastStyle.success,
                                          );
                                        }
                                      },
                                      child: const Text('複製'),
                                    ),
                                  TextButton(
                                    onPressed: () => Navigator.pop(dlgCtx),
                                    child: const Text('關閉'),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                        const Divider(height: 16),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.info_outline),
                          title: const Text('關於 / 資料來源'),
                          subtitle: const Text(
                            '查看地點搜尋及公共交通開放資料授權聲明',
                            style: TextStyle(fontSize: 12),
                          ),
                          trailing: const Icon(Icons.chevron_right, size: 18),
                          onTap: () {
                            showDialog<void>(
                              context: sheetCtx,
                              builder: (dlgCtx) => AlertDialog(
                                title: const Text('關於 / 資料來源'),
                                content: const SingleChildScrollView(
                                  child: Text(
                                    '• 資料一線通 (DATA.GOV.HK) 及醫院管理局開放資料\n'
                                    '• 地政總署地理資訊地圖 (GeoData) 即時地點搜尋\n'
                                    '• 政府資訊科技總監辦公室 (OGCIO) 地址搜尋服務\n'
                                    '• © OpenStreetMap contributors (ODbL)\n'
                                    '• 本地交通路線及港鐵出口參考資料',
                                    style: TextStyle(fontSize: 13, height: 1.5),
                                  ),
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(dlgCtx),
                                    child: const Text('關閉'),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              );
            },
          );
        },
      );
    },
  );
}
