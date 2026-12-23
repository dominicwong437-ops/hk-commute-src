import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import '../l10n/app_strings.dart';
import '../services/app_prefs.dart';
import '../services/cache_manager.dart';
import '../services/error_diagnostics_service.dart';
import '../services/remote_data_service.dart';
import '../theme/app_tokens.dart';
import 'top_toast.dart';

String _withTimestamp(String message) {
  final now = DateTime.now();
  final hh = now.hour.toString().padLeft(2, '0');
  final mm = now.minute.toString().padLeft(2, '0');
  return '$message · $hh:$mm';
}

String _buildDiagnosticsText(
  String? errText,
  RemoteDataService rSvc,
  ErrorDiagnosticsService diag,
) {
  final buf = StringBuffer();
  buf.writeln(errText ?? '無錯誤紀錄');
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
        final suffix = entry.value > 1 ? ' ×${entry.value}' : '';
        buf.writeln('• ${entry.key}$suffix');
      }
    }
  }
  return buf.toString().trimRight();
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
  bool isDiagnosticsDialogOpen = false;
  String? clearCacheStatus;
  String? resetPlannerStatus;
  String? checkUpdatesStatus;
  String? diagnosticsStatus;
  final diag = ErrorDiagnosticsService.instance;
  final Future<String?> lastErrorFuture = diag.readLastError();

  showModalBottomSheet(
    context: context,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    elevation: 0,
    showDragHandle: false,
    isScrollControlled: true,
    clipBehavior: Clip.antiAlias,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (ctx) {
      return StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          return AnimatedBuilder(
            animation: AppPrefs.instance,
            builder: (context, _) {
              final prefs = AppPrefs.instance;
              final t = AppTokens.of(context);
              final rSvc = remoteDataService ?? RemoteDataService.instance;

              return Material(
                color: t.canvas,
                clipBehavior: Clip.antiAlias,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
                ),
                child: SafeArea(
                  top: true,
                  child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        color: t.surface,
                        border: Border(
                          bottom: BorderSide(color: t.border, width: 1),
                        ),
                      ),
                      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              AppStrings.settingsSheetTitle,
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                color: t.ink,
                              ),
                            ),
                          ),
                          InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () => Navigator.pop(sheetCtx),
                            child: Container(
                              height: 44,
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              alignment: Alignment.center,
                              child: Text(
                                '完成',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: t.brand,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _SettingsSectionHeader(title: '顯示', tokens: t),
                            const SizedBox(height: 8),
                            _SettingsCard(
                              tokens: t,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.baseline,
                                        textBaseline: TextBaseline.alphabetic,
                                        children: [
                                          Expanded(
                                            child: Text(
                                              '字體大小',
                                              style: TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.w700,
                                                color: t.ink,
                                              ),
                                            ),
                                          ),
                                          Text(
                                            '預覽：',
                                            style: TextStyle(
                                              fontSize: 13,
                                              color: t.muted,
                                            ),
                                          ),
                                          Text(
                                            '36 分鐘',
                                            style: TextStyle(
                                              fontSize: 16 *
                                                  prefs.fontSize.scaleFactor,
                                              fontWeight: FontWeight.w700,
                                              color: t.ink,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 12),
                                      _SegmentedBox(
                                        tokens: t,
                                        items: [
                                          (
                                            AppStrings.fontSizeSmall,
                                            13.0,
                                            prefs.fontSize == AppFontSize.small,
                                            () => prefs.setFontSize(
                                              AppFontSize.small,
                                            ),
                                          ),
                                          (
                                            AppStrings.fontSizeMedium,
                                            15.0,
                                            prefs.fontSize ==
                                                AppFontSize.medium,
                                            () => prefs.setFontSize(
                                              AppFontSize.medium,
                                            ),
                                          ),
                                          (
                                            AppStrings.fontSizeLarge,
                                            17.0,
                                            prefs.fontSize == AppFontSize.large,
                                            () => prefs.setFontSize(
                                              AppFontSize.large,
                                            ),
                                          ),
                                          (
                                            AppStrings.fontSizeExtraLarge,
                                            19.0,
                                            prefs.fontSize ==
                                                AppFontSize.extraLarge,
                                            () => prefs.setFontSize(
                                              AppFontSize.extraLarge,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                Divider(height: 1, thickness: 1, color: t.divider),
                                Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        AppStrings.themeModeSectionTitle,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: t.muted,
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      _SegmentedBox(
                                        tokens: t,
                                        items: [
                                          (
                                            AppStrings.themeModeLight,
                                            14.0,
                                            prefs.themeMode != ThemeMode.dark,
                                            () => prefs.setThemeMode(
                                              ThemeMode.light,
                                            ),
                                          ),
                                          (
                                            AppStrings.themeModeDark,
                                            14.0,
                                            prefs.themeMode == ThemeMode.dark,
                                            () => prefs.setThemeMode(
                                              ThemeMode.dark,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 20),
                            _SettingsSectionHeader(title: '路線偏好', tokens: t),
                            const SizedBox(height: 8),
                            _SettingsCard(
                              tokens: t,
                              children: [
                                _SwitchSettingRow(
                                  tokens: t,
                                  title: AppStrings.avoidHighFareRoutesTitle(),
                                  subtitle:
                                      AppStrings.avoidHighFareRoutesSubtitle(
                                    enabled: prefs.avoidHighFareRoutes,
                                  ),
                                  value: prefs.avoidHighFareRoutes,
                                  onChanged: (v) =>
                                      prefs.setAvoidHighFareRoutes(v),
                                ),
                                Divider(height: 1, thickness: 1, color: t.divider),
                                _SwitchSettingRow(
                                  tokens: t,
                                  title: AppStrings.ecoModeTitle,
                                  subtitle: AppStrings.ecoModeSubtitle,
                                  value: prefs.ecoDataSaver,
                                  onChanged: (v) => prefs.setEcoDataSaver(v),
                                ),
                              ],
                            ),
                            const SizedBox(height: 20),
                            _SettingsSectionHeader(title: '資料', tokens: t),
                            const SizedBox(height: 8),
                            _SettingsCard(
                              tokens: t,
                              children: [
                                if (onResetPlannerInputs != null) ...[
                                  _ActionSettingRow(
                                    tokens: t,
                                    title: AppStrings.checkRemoteUpdatesTitle,
                                    subtitle: checkUpdatesStatus,
                                    trailing: isCheckingUpdates
                                        ? const SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : checkUpdatesStatus != null
                                            ? null
                                            : Text(
                                                '檢查',
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w700,
                                                  color: t.brand,
                                                ),
                                              ),
                                    onTap: isCheckingUpdates
                                        ? null
                                        : () async {
                                            setSheetState(
                                              () => isCheckingUpdates = true,
                                            );
                                            try {
                                              final result = await rSvc
                                                  .checkForUpdatesNow();
                                              final sizeSuffix =
                                                  rSvc.lastDownloadedBytes > 0
                                                      ? '（${CacheManager.formatBytesHuman(rSvc.lastDownloadedBytes)}）'
                                                      : '';
                                              final (msg, style) =
                                                  switch (result) {
                                                RemoteDataCheckResult.updated =>
                                                  (
                                                    rSvc.lastUpdateIncludedBinary
                                                        ? '已下載新路線資料（重啟後生效${rSvc.lastDownloadedBytes > 0 ? '，${CacheManager.formatBytesHuman(rSvc.lastDownloadedBytes)}' : ''}）'
                                                        : '${AppStrings.checkRemoteUpdatesUpdated}$sizeSuffix',
                                                    TopToastStyle.success,
                                                  ),
                                                RemoteDataCheckResult
                                                      .alreadyLatest =>
                                                  (
                                                    AppStrings
                                                        .checkRemoteUpdatesLatest,
                                                    TopToastStyle.info,
                                                  ),
                                                RemoteDataCheckResult.failed =>
                                                  (
                                                    AppStrings
                                                        .checkRemoteUpdatesFailed,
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
                                                  () =>
                                                      isCheckingUpdates = false,
                                                );
                                              }
                                            }
                                          },
                                  ),
                                  Divider(
                                    height: 1,
                                    thickness: 1,
                                    color: t.divider,
                                  ),
                                  _ActionSettingRow(
                                    tokens: t,
                                    title: '重設規劃輸入',
                                    subtitle: resetPlannerStatus ??
                                        '將起點、目的地、出發時間、車費設定及篩選條件還原為預設值',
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
                                                  () => isResettingPlanner =
                                                      false,
                                                );
                                              }
                                            }
                                          },
                                  ),
                                  Divider(
                                    height: 1,
                                    thickness: 1,
                                    color: t.divider,
                                  ),
                                ],
                                _ActionSettingRow(
                                  tokens: t,
                                  title: isClearingCache
                                      ? AppStrings.clearingCache
                                      : AppStrings.clearCacheTitle,
                                  titleColor: t.danger,
                                  subtitle: clearCacheStatus ??
                                      AppStrings.clearCacheSubtitle,
                                  trailing: isClearingCache
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : null,
                                  onTap: isClearingCache
                                      ? null
                                      : () async {
                                          final estBytes = CacheManager
                                              .estimateTotalCacheBytes();
                                          final sizeLabel =
                                              CacheManager.formatBytesHuman(
                                            estBytes,
                                          );
                                          final confirmed =
                                              await showDialog<bool>(
                                            context: sheetCtx,
                                            builder: (dialogCtx) => AlertDialog(
                                              title: const Text(
                                                AppStrings
                                                    .clearCacheDialogTitle,
                                              ),
                                              content: Text(
                                                AppStrings.clearCacheDialogBody(
                                                  sizeLabel,
                                                ),
                                              ),
                                              actions: [
                                                TextButton(
                                                  onPressed: () =>
                                                      Navigator.pop(
                                                    dialogCtx,
                                                    false,
                                                  ),
                                                  child: const Text(
                                                    AppStrings.cancel,
                                                  ),
                                                ),
                                                FilledButton(
                                                  onPressed: () =>
                                                      Navigator.pop(
                                                    dialogCtx,
                                                    true,
                                                  ),
                                                  child: const Text(
                                                    AppStrings
                                                        .clearCacheConfirm,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          );
                                          if (confirmed != true) return;

                                          setSheetState(
                                            () => isClearingCache = true,
                                          );
                                          try {
                                            final res =
                                                await (clearCacheAction ??
                                                    CacheManager.clearAll)();
                                            onCacheCleared?.call();
                                            final msg =
                                                AppStrings.clearCacheSuccess(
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
                                            final msg =
                                                AppStrings.clearCacheFailure(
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
                                Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: t.divider,
                                ),
                                _WalkSpeedSettingRow(
                                  tokens: t,
                                  speedKmh: AppPrefs.instance.walkSpeedKmh,
                                  onChanged: (v) {
                                    AppPrefs.instance.setWalkSpeedKmh(v);
                                    setSheetState(() {});
                                  },
                                ),
                                Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: t.divider,
                                ),
                                _ActionSettingRow(
                                  tokens: t,
                                  title: '關於 / 資料來源',
                                  subtitle: '查看地點搜尋及公共交通開放資料授權聲明',
                                  trailing: Icon(
                                    Icons.chevron_right,
                                    size: 18,
                                    color: t.subtle,
                                  ),
                                  onTap: () {
                                    showDialog<void>(
                                      context: sheetCtx,
                                      builder: (dlgCtx) => AlertDialog(
                                        title: const Text('關於 / 資料來源'),
                                        content: const SingleChildScrollView(
                                          child: Text(
                                            '• 資料一線通 (DATA.GOV.HK) 及醫院管理局開放資料\n'
                                            '• 地政總署地理資訊地圖 (GeoData) 即時地點搜尋\n'
                                            '• 地政總署 三維行人路網\n'
                                            '• Digital Terrain Model, Survey and Mapping Office, Lands Department, HKSAR, via DATA.GOV.HK\n'
                                            '• 政府資訊科技總監辦公室 (OGCIO) 地址搜尋服務\n'
                                            '• © OpenStreetMap contributors (ODbL) — 地點及步行距離資料 (2026-12-02)\n'
                                            '• 本地交通路線及港鐵出口參考資料\n'
                                            '• 巴士轉乘優惠資料參考 香港巴士大典 (hkbus.fandom.com)，CC-BY-SA 3.0\n'
                                            '• 路線及車費資料參考 HK Bus Crawling@2021 (github.com/hkbus/hk-bus-crawling)\n'
                                            '• 路線幾何資料來自香港特別行政區政府空間數據共享平台 (CSDI) 門戶網站，須遵守 CSDI 使用條款 (https://portal.csdi.gov.hk/csdi-webpage/doc/TNC)；相關知識產權屬香港特別行政區政府及有關機構所有\n'
                                            '• 路線幾何整合參考 hkbus/route-waypoints (GPL-2.0, https://github.com/hkbus/route-waypoints)\n'
                                            '• © OpenStreetMap contributors（部份路線幾何參考資料）',
                                            style: TextStyle(
                                              fontSize: 13,
                                              height: 1.5,
                                            ),
                                          ),
                                        ),
                                        actions: [
                                          TextButton(
                                            onPressed: () =>
                                                Navigator.pop(dlgCtx),
                                            child: const Text('關閉'),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              ],
                            ),
                            const SizedBox(height: 20),
                            FutureBuilder<String?>(
                              future: lastErrorFuture,
                              builder: (context, snapshot) {
                                final errText = snapshot.data;
                                final displayText = _buildDiagnosticsText(
                                  errText,
                                  rSvc,
                                  diag,
                                );
                                final remoteTotal = rSvc.fileStatuses.length;
                                final remoteOk = rSvc.fileStatuses.values
                                    .where((s) => s.lastRejection == null)
                                    .length;

                                Future<void> openDiagnosticsDialog() async {
                                  final freshErr = await diag.readLastError();
                                  final freshText = _buildDiagnosticsText(
                                    freshErr,
                                    rSvc,
                                    diag,
                                  );
                                  if (!sheetCtx.mounted) return;
                                  setSheetState(
                                    () => isDiagnosticsDialogOpen = true,
                                  );
                                  try {
                                    await showDialog<void>(
                                      context: sheetCtx,
                                      builder: (dlgCtx) => AlertDialog(
                                        title: const Text('診斷 / 上次錯誤'),
                                        content: SingleChildScrollView(
                                          child: SelectableText(
                                            freshText,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontFamily: 'monospace',
                                            ),
                                          ),
                                        ),
                                        actions: [
                                          if (freshErr != null ||
                                              diag.lastSearchQuery != null)
                                            TextButton(
                                              onPressed: () async {
                                                await Clipboard.setData(
                                                  ClipboardData(
                                                    text: freshText,
                                                  ),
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
                                                    style:
                                                        TopToastStyle.success,
                                                  );
                                                }
                                              },
                                              child: const Text('複製'),
                                            ),
                                          TextButton(
                                            onPressed: () =>
                                                Navigator.pop(dlgCtx),
                                            child: const Text('關閉'),
                                          ),
                                        ],
                                      ),
                                    );
                                  } finally {
                                    if (sheetCtx.mounted) {
                                      setSheetState(
                                        () => isDiagnosticsDialogOpen = false,
                                      );
                                    }
                                  }
                                }

                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: GestureDetector(
                                            onTap: openDiagnosticsDialog,
                                            behavior: HitTestBehavior.opaque,
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                vertical: 6,
                                              ),
                                              child: Text(
                                                '診斷 / 上次錯誤',
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w700,
                                                  color: t.muted,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                        InkWell(
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          onTap: () async {
                                            await Clipboard.setData(
                                              ClipboardData(text: displayText),
                                            );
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
                                          child: Container(
                                            height: 36,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                            ),
                                            decoration: BoxDecoration(
                                              color: t.surface,
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              border: Border.all(
                                                color: t.borderStrong,
                                                width: 1,
                                              ),
                                            ),
                                            alignment: Alignment.center,
                                            child: Text(
                                              '複製全部',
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
                                    if (diagnosticsStatus != null) ...[
                                      const SizedBox(height: 4),
                                      Text(
                                        diagnosticsStatus!,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: t.muted,
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 8),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        _DiagStatusTag(
                                          label: errText == null
                                              ? '無錯誤'
                                              : '有錯誤紀錄',
                                          bg: errText == null
                                              ? t.positiveBg
                                              : t.warnBg,
                                          fg: errText == null
                                              ? t.positive
                                              : t.warnInk,
                                        ),
                                        if (remoteTotal > 0)
                                          _DiagStatusTag(
                                            label:
                                                '$remoteOk/$remoteTotal 遠端資料',
                                            bg: remoteOk == remoteTotal
                                                ? t.positiveBg
                                                : t.warnBg,
                                            fg: remoteOk == remoteTotal
                                                ? t.positive
                                                : t.warnInk,
                                          ),
                                        if (diag.lastSearchQuery != null)
                                          _DiagStatusTag(
                                            label:
                                                '上次搜尋 ${diag.lastSearchTopResults.length} 筆',
                                            bg: t.surfaceHigh,
                                            fg: t.ink,
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 8),
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(12),
                                      decoration: BoxDecoration(
                                        color: t.navBg,
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: isDiagnosticsDialogOpen
                                          ? const SizedBox(height: 48)
                                          : Text(
                                              displayText,
                                              style: const TextStyle(
                                                fontFamily: 'monospace',
                                                fontSize: 11.5,
                                                height: 1.55,
                                                color: Color(0xFFE8E6DF),
                                              ),
                                            ),
                                    ),
                                  ],
                                );
                              },
                            ),
                            const SizedBox(height: 8),
                          ],
                        ),
                      ),
                    ),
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

class _SettingsSectionHeader extends StatelessWidget {
  const _SettingsSectionHeader({
    required this.title,
    required this.tokens,
  });

  final String title;
  final AppPaletteTokens tokens;

  @override
  Widget build(BuildContext context) {
    return Text(
      title,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: tokens.muted,
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({
    required this.tokens,
    required this.children,
  });

  final AppPaletteTokens tokens;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tokens.border, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }
}

class _SegmentedBox extends StatelessWidget {
  const _SegmentedBox({
    required this.tokens,
    required this.items,
  });

  final AppPaletteTokens tokens;
  final List<(String label, double fontSize, bool selected, VoidCallback onTap)>
      items;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderStrong, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0)
              Container(
                width: 1,
                height: 44,
                color: tokens.borderStrong,
              ),
            Expanded(
              child: InkWell(
                onTap: items[i].$4,
                child: Container(
                  height: 44,
                  color: items[i].$3 ? tokens.ink : tokens.surface,
                  alignment: Alignment.center,
                  child: Text(
                    items[i].$1,
                    style: TextStyle(
                      fontSize: items[i].$2,
                      fontWeight:
                          items[i].$3 ? FontWeight.w700 : FontWeight.w400,
                      color: items[i].$3 ? tokens.surface : tokens.ink,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SwitchSettingRow extends StatelessWidget {
  const _SwitchSettingRow({
    required this.tokens,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final AppPaletteTokens tokens;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => onChanged(!value),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: tokens.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 13,
                        color: tokens.muted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Switch(
                value: value,
                onChanged: onChanged,
                activeThumbColor: tokens.surface,
                activeTrackColor: tokens.positive,
                inactiveThumbColor: tokens.surface,
                inactiveTrackColor: tokens.borderStrong,
                trackOutlineColor:
                    WidgetStateProperty.all(Colors.transparent),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionSettingRow extends StatelessWidget {
  const _ActionSettingRow({
    required this.tokens,
    required this.title,
    this.titleColor,
    this.subtitle,
    this.trailing,
    this.onTap,
  });

  final AppPaletteTokens tokens;
  final String title;
  final Color? titleColor;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 16,
                        color: titleColor ?? tokens.ink,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: tokens.muted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 10),
                trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _DiagStatusTag extends StatelessWidget {
  const _DiagStatusTag({
    required this.label,
    required this.bg,
    required this.fg,
  });

  final String label;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }
}

class _WalkSpeedSettingRow extends StatelessWidget {
  const _WalkSpeedSettingRow({
    required this.tokens,
    required this.speedKmh,
    required this.onChanged,
  });

  final AppPaletteTokens tokens;
  final double speedKmh;
  final ValueChanged<double> onChanged;

  static const _presets = <(String, double)>[
    ('慢', 3.3),
    ('標準', AppPrefs.kDefaultWalkSpeedKmh),
    ('快', 5.0),
  ];

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '步行速度',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: t.ink,
                ),
              ),
              Text(
                '${speedKmh.toStringAsFixed(1)} km/h',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: t.brand,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              for (int i = 0; i < _presets.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(
                  child: ChoiceChip(
                    label: Center(child: Text(_presets[i].$1)),
                    selected: (speedKmh - _presets[i].$2).abs() < 0.05,
                    onSelected: (_) => onChanged(_presets[i].$2),
                    selectedColor: t.brand.withValues(alpha: 0.18),
                    labelStyle: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: (speedKmh - _presets[i].$2).abs() < 0.05
                          ? t.brand
                          : t.ink,
                    ),
                    side: BorderSide(
                      color: (speedKmh - _presets[i].$2).abs() < 0.05
                          ? t.brand
                          : t.divider,
                    ),
                    showCheckmark: false,
                  ),
                ),
              ],
            ],
          ),
          Slider(
            value: speedKmh.clamp(
                AppPrefs.kMinWalkSpeedKmh, AppPrefs.kMaxWalkSpeedKmh),
            min: AppPrefs.kMinWalkSpeedKmh,
            max: AppPrefs.kMaxWalkSpeedKmh,
            divisions: 30,
            activeColor: t.brand,
            inactiveColor: t.divider,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}
