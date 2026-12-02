/// Centralized user-facing UI strings prepared for future English localization.
///
/// All new and modified user-facing text should be referenced from [AppStrings]
/// rather than hardcoded inline in widgets or services.
class AppStrings {
  AppStrings._();

  // Route Search Screen
  static const String routeSearchHint = '搜尋路線編號、總站或渡輪（如：258D、505、K51、長洲）';
  static String favoritesChip(int count) => '已收藏 ($count)';
  static String allRoutesChip(int count) => '全部 ($count)';
  static const String emptyFavoriteRoutes = '暫未收藏常用路線，點擊路線右側星號即可加入收藏';
  static const String emptySearchRoutes = '找不到符合的路線，請嘗試其他路線號或總站名';
  static const String emptyInServiceSearchRoutes = '目前沒有服務中的路線';

  // Nearby Map Screen
  static String mergedStopSubtitle(int stopCount, int routeCount) =>
      '合併 $stopCount 個同名站點 · $routeCount 條路線';

  // Cache Management (Settings)
  static const String clearCacheTitle = '清除快取';
  static const String clearCacheSubtitle = '清除到站時間、交通消息、地圖磚及熱更新快取（保留收藏及設定）';
  static const String clearCacheDialogTitle = '確認清除快取？';
  static const String clearCacheConfirm = '立即清除';
  static const String cancel = '取消';
  static const String clearingCache = '正在清除快取...';
  static String clearCacheDialogBody(String sizeLabel) =>
      '將會清除以下暫存資料（預計釋放 $sizeLabel）：\n'
      '• 即時到站時間（ETA）及地點搜尋快取\n'
      '• 交通消息快取\n'
      '• 地圖磚暫存快取\n'
      '• 熱更新下載檔（將回退至內置版本，之後可重新檢查更新）\n\n'
      '您的收藏車站／路線、家／公司、最近搜尋及個人設定將會完整保留。';
  static String clearCacheSuccess(String sizeMb) => '已清除快取（$sizeMb MB）';
  static String clearCacheFailure(String error) => '清除快取失敗：$error';

  // Fare & Concession
  static const String farePendingConfirm = '票價待確認';

  // Location fallback
  static const String locationCoarseNotice = '已使用大概位置定位';

  // MTR Service Status & First/Last Train
  static const String mtrServiceStatusTitle = '港鐵路綫服務狀況';
  static const String mtrServiceNormal = '列車服務正常';
  static const String mtrServiceAlert = '服務受阻／特別安排';
  static const String mtrServiceClosed = '非服務時段';
  static const String mtrFirstLastTrainLabel = '首尾班車';
  static const String mtrStatusRefresh = '更新狀況';
  // Stage 5: Automated Eco & Bad Weather Detection
  static const String autoEcoActiveTooltip = '省電省數據模式（已開啟）';
  static const String ecoModeTitle = '省電省數據模式';
  static const String ecoModeSubtitle =
      '首次搜尋不自動抓取 ETA（按「更新路線及班次」或「更新即時班次」時抓取一次）、地圖減少快取緩衝、延長交通消息及 GPS 快取。';
  static const String autoBadWeatherTag = '惡劣天氣自動避雨';
  static String autoBadWeatherBanner(String detail) =>
      detail.isEmpty ? '天文台生效警告：已自動優先推薦少步行／避雨路線' : '天文台$detail：已自動優先推薦少步行／避雨路線';

  static const String mtrStatusUpdatedNote = '資料綜合運輸署即時交通消息及港鐵常規服務時間表';
  static const String settingsSheetTitle = '顯示、外觀與省電設定';
  static const String checkRemoteUpdatesTitle = '立即檢查資料更新';
  static const String checkRemoteUpdatesSubtitle = '手動檢查最新車費、假日及路線資料';
  static const String checkRemoteUpdatesUpdated = '已下載最新資料（重啟應用程式後生效）';
  static const String checkRemoteUpdatesLatest = '資料已是最新版本';
  static const String checkRemoteUpdatesFailed = '檢查更新失敗，請稍後再試';
  static const String fontSizeSectionTitle = '字體大小（即時套用至全應用程式）';
  static const String fontSizeSmall = '小';
  static const String fontSizeMedium = '標準';
  static const String fontSizeLarge = '大';
  static const String fontSizeExtraLarge = '特大';
  static const String themeModeSectionTitle = '外觀模式（地圖保持淺色顯示）';
  static const String themeModeLight = '淺色';
  static const String themeModeDark = '深色';

  // Route search screen
  static String routeToDest(String dest) => '往 $dest';
  static const String sectionFareBadge = '分段';
  static String routeOriginSummary(String orig, String hours, int stops) =>
      '由 $orig 開出 · $hours ($stops站)';
  static String approxMinutes(int min) => '約 $min 分鐘';
  static const String removeFavorite = '取消收藏';
  static const String favoriteRoute = '收藏路線';

  // Nearby map & Home page
  static const String gpsLocateFailed = 'GPS 定位失敗';
  static String locatedTo(String name) => '已定位至：$name';
  static const String setAsOrigin = '設為起點';
  static const String setAsDest = '設為目的地';
  static const String collapseRoutes = '收合路線';
  static String routesAndEtaCount(int count) => '路線及到站 ($count)';
  static const String noMatchingRoutesAtStop = '此站暫無符合篩選條件的路線';
  static String companyRoutesAndEtaHeader(int count) => '各公司路線及到站時間 ($count)';
  static const String loadingEllipsis = '載入中...';
  static const String refreshEta = '更新到站';
  static const String queryingEllipsis = '查詢中...';
  static const String tapToLoad = '點擊載入';
  static const String noUpcomingDeparture = '暫無班次';
  static const String etaUnavailable = '暫時未能取得到站時間 (ETA unavailable)';
  static String loadMoreEta(int remaining) => '載入更多到站時間（餘 $remaining 條）';
  static const String loadingNextBatch = '載入下一批中...';
  static const String noOperatingRoutesInRadius = '此範圍內暫無服務中路線，請調大搜尋範圍';
  static const String dataUpdatedDatePrefix = '資料更新日期：';

  static String extraStopsHint(List<String> stopNames, {bool isEn = false}) {
    if (stopNames.isEmpty) return '';
    final shown = stopNames.take(2).join(isEn ? ', ' : '、');
    final hasMore = stopNames.length > 2;
    if (isEn) {
      return hasMore
          ? 'Some trips also stop at: $shown, etc.'
          : 'Some trips also stop at: $shown';
    }
    return hasMore ? '部分班次加停：$shown等' : '部分班次加停：$shown';
  }

  static String viaNote(String via, {bool isEn = false}) =>
      isEn ? 'via $via' : '經 $via';

  static String circularShort({bool isEn = false}) =>
      isEn ? 'Circular' : '循環';

  static String higherFareLabel({bool isEn = false}) =>
      isEn ? 'Higher fare' : '較貴';

  static String avoidHighFareRoutesTitle({bool isEn = false}) =>
      isEn ? 'Avoid unnecessary high-fare routes' : '避免不必要高車費路線';

  static String avoidHighFareRoutesSubtitle({
    bool isEn = false,
    bool enabled = true,
  }) {
    if (enabled) {
      return isEn
          ? 'Avoid unnecessary cross-harbour, airport & border routes'
          : '避開非必要過海、機場及口岸路線';
    }
    return isEn
        ? 'Show all routes without these limits'
        : '顯示所有路線，不設相關限制';
  }

  static String ferryOrdinaryWeekdayLabel({
    DateTime? hkTime,
    Set<String> holidays = const {},
    bool isEn = false,
  }) {
    final dt = hkTime ?? DateTime.now().toUtc().add(const Duration(hours: 8));
    final yyyymmdd =
        '${dt.year.toString().padLeft(4, '0')}${dt.month.toString().padLeft(2, '0')}${dt.day.toString().padLeft(2, '0')}';
    final isSunOrPh =
        dt.weekday == DateTime.sunday || holidays.contains(yyyymmdd);
    if (isEn) {
      final dayPart = isSunOrPh
          ? 'Sun/PH fare may be higher'
          : 'Ordinary class, weekday';
      return dayPart;
    }
    final dayPart = isSunOrPh ? '假日車費可能較高' : '普通位・平日';
    return dayPart;
  }
}
