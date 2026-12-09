// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get appTitle => '红果影院';

  @override
  String get navHome => '首页';

  @override
  String get navDiscover => '发现';

  @override
  String get navRankings => '榜单';

  @override
  String get navSearch => '搜索';

  @override
  String get navLibrary => '收藏';

  @override
  String get navAccount => '账号';

  @override
  String get navSettings => '设置';

  @override
  String actionContinueEp(int n) {
    return '继续第 $n 集';
  }

  @override
  String get actionEpisodes => '剧集';

  @override
  String get actionJumpToEpisode => '跳转剧集';

  @override
  String get actionFavorite => '收藏';

  @override
  String get actionRelatedSeasons => '相关剧集';

  @override
  String get actionRelatedWorks => '相关推荐';

  @override
  String get actionProducerWorks => '出品方作品';

  @override
  String get actionViewFullTitle => '查看完整标题';

  @override
  String get actionScanToSearch => '用手机扫码搜索';

  @override
  String get actionScanWithApp => '用红果 App 扫码登录';

  @override
  String get playerPlay => '播放';

  @override
  String get playerPause => '暂停';

  @override
  String get playerReplay10 => '后退 10 秒';

  @override
  String get playerForward10 => '前进 10 秒';

  @override
  String get playerNextEpisode => '下一集';

  @override
  String get playerPrevEpisode => '上一集';

  @override
  String get playerSpeed => '倍速';

  @override
  String get playerQuality => '清晰度';

  @override
  String get errorTitle => '出了点问题';

  @override
  String get errorRetry => '重试';

  @override
  String get errorDetails => '错误详情';

  @override
  String get themeMidnight => '午夜';

  @override
  String get themeDaylight => '日光';

  @override
  String get themeWarmPaper => '暖纸';

  @override
  String get themeForest => '森林';

  @override
  String get themeDeepSea => '深海';

  @override
  String get glassLiquid => '液态玻璃';

  @override
  String get glassFrosted => '磨砂（省电）';

  @override
  String get glassHighContrast => '高对比';

  @override
  String get settingsAppearance => '外观';

  @override
  String get settingsPlayback => '播放';

  @override
  String get settingsDanmaku => '弹幕';

  @override
  String get settingsDiagnostics => '诊断';

  @override
  String get diagnosticsDeviceId => '设备 ID';

  @override
  String get diagnosticsAppVersion => '应用版本';

  @override
  String get diagnosticsCacheSize => '缓存大小';

  @override
  String get disclaimer => '本应用为非官方客户端，所有内容版权归原作者所有。';

  @override
  String get commonCancel => '取消';

  @override
  String get commonConfirm => '确定';

  @override
  String get commonOn => '开';

  @override
  String get commonOff => '关';

  @override
  String get commonLoading => '加载中…';

  @override
  String get commonLoadMore => '加载更多';

  @override
  String get commonEmpty => '暂无内容';

  @override
  String get commonSignIn => '登录';

  @override
  String get commonClear => '清除';

  @override
  String get commonClose => '关闭';

  @override
  String get commonRefresh => '刷新';

  @override
  String get homePlayEp1 => '播放第 1 集';

  @override
  String get homeUnfavorite => '取消收藏';

  @override
  String get homeLoadingNextBatch => '正在加载下一批剧集…';

  @override
  String actionRelatedCount(int n) {
    return '相关推荐（$n）';
  }

  @override
  String detailSeasonNumber(int n) {
    return '第 $n 季';
  }

  @override
  String homeFavoritedToast(String title) {
    return '已收藏 · $title';
  }

  @override
  String homeUnfavoritedToast(String title) {
    return '已取消收藏 · $title';
  }

  @override
  String get discoverTagUnmatched => '该标签暂无筛选，已转到搜索';

  @override
  String get discoverFilters => '筛选';

  @override
  String get discoverAll => '全部';

  @override
  String get discoverHideFilters => '收起筛选';

  @override
  String get discoverShowFilters => '展开筛选';

  @override
  String get discoverReset => '重置';

  @override
  String get discoverAllTypes => '全部类型';

  @override
  String get searchPlaceholder => '搜索剧名';

  @override
  String get searchRecent => '最近搜索';

  @override
  String get searchEmptyTitle => '没有找到相关内容';

  @override
  String get searchEmptyBody => '换个关键词试试';

  @override
  String get searchExploreHome => '去首页看看';

  @override
  String get searchSpace => '空格';

  @override
  String get searchBackspace => '删除';

  @override
  String get searchPhoneTitle => '在手机上搜索';

  @override
  String get searchPhoneHint => '同一 Wi-Fi 下扫码，选好剧集直接在电视上播放';

  @override
  String get searchPhoneUnavailable => '未检测到局域网地址';

  @override
  String get rankingHot => '热播榜';

  @override
  String get rankingNew => '新剧榜';

  @override
  String get rankingSoaring => '飙升榜';

  @override
  String get rankingComic => '漫剧榜';

  @override
  String get rankingBoardAll => '综合榜';

  @override
  String get rankingBoardReal => '真人剧榜';

  @override
  String get rankingBoardComic => '漫剧榜';

  @override
  String get rankingBoardAi => 'AI 剧榜';

  @override
  String detailTotalEpisodes(int n) {
    return '共 $n 集';
  }

  @override
  String get detailSynopsis => '简介';

  @override
  String detailProducer(String name) {
    return '出品方：$name';
  }

  @override
  String get detailReserve => '预约';

  @override
  String get detailReserved => '已预约';

  @override
  String get detailSignInToReserve => '登录后可预约';

  @override
  String get detailUpcoming => '待上线';

  @override
  String get detailFullTitle => '完整标题';

  @override
  String get playerComments => '评论';

  @override
  String get playerDanmakuSettings => '弹幕设置';

  @override
  String get playerMoreSettings => '更多设置';

  @override
  String get playerBackToEpisodes => '返回选集';

  @override
  String get playerSwitchQuality => '切换清晰度';

  @override
  String get playerSleepTimer => '定时关闭';

  @override
  String get playerSleepOff => '关闭';

  @override
  String get playerAspect => '画面比例';

  @override
  String get playerRotation => '旋转';

  @override
  String get playerAutoDowngrade => '自动降低清晰度';

  @override
  String get playerPersistentProgress => '常驻进度条';

  @override
  String get playerCrossSeason => '跨季自动播放';

  @override
  String get playerDanmakuOpacity => '不透明度';

  @override
  String get playerDanmakuFontScale => '字号';

  @override
  String get playerDanmakuLanes => '最大轨道';

  @override
  String get accountSignInTitle => '扫码登录';

  @override
  String get accountSignOut => '退出登录';

  @override
  String get accountWaitingScan => '等待扫码…';

  @override
  String get accountScanned => '已扫码，请在手机上确认';

  @override
  String get accountExpired => '二维码已过期';

  @override
  String get accountRefreshQr => '刷新二维码';

  @override
  String get accountScanInstructions => '打开红果 App → 扫一扫';

  @override
  String get accountCloudNotProvisioned =>
      '此账号尚未开通云端同步。请先在红果官方 App 中登录一次，然后重试。';

  @override
  String get accountLogoutConfirm => '退出后本机的收藏和观看记录不会被删除。';

  @override
  String get libraryLocal => '本机';

  @override
  String get libraryAccountTab => '账户';

  @override
  String get libraryFavorites => '收藏';

  @override
  String get libraryWatchHistory => '观看记录';

  @override
  String get libraryCloudHistory => '云端记录';

  @override
  String get libraryReservations => '预约';

  @override
  String get libraryOnline => '已上线';

  @override
  String get libraryUpcoming => '待上线';

  @override
  String get librarySignInPrompt => '登录后可同步云端收藏与观看记录';

  @override
  String get libraryResumeBadge => '续看';

  @override
  String get libraryEmpty => '还没有内容';

  @override
  String get settingsLanguage => '语言';

  @override
  String get settingsSearch => '搜索';

  @override
  String get settingsSearchSystemIme => '使用系统输入法';

  @override
  String get settingsSearchSystemImeHint => '使用电视系统输入法替代内置字母键盘，支持中文、拼音和语音输入。';

  @override
  String get settingsStorageCache => '存储与缓存';

  @override
  String get settingsAbout => '关于';

  @override
  String get settingsFollowSystem => '跟随系统';

  @override
  String get settingsChinese => '中文';

  @override
  String get settingsEnglish => 'English';

  @override
  String get diagnosticsApiLevel => '系统版本';

  @override
  String get diagnosticsCpuAbi => 'CPU 架构';

  @override
  String get diagnosticsPlayerBackend => '播放器内核';

  @override
  String get diagnosticsDecoders => '硬件解码器';

  @override
  String get diagnosticsIdentity => '设备标识';

  @override
  String get diagnosticsReregister => '重新注册标识';

  @override
  String get diagnosticsImageCache => '图片缓存';

  @override
  String get diagnosticsClearCache => '清除缓存';

  @override
  String get diagnosticsCoverCache => '封面缓存';

  @override
  String get diagnosticsClearCoverCache => '清除封面缓存';

  @override
  String get diagnosticsHealthProbe => '运行健康检查';

  @override
  String get diagnosticsLogs => '日志';

  @override
  String get diagnosticsNotDetected => '未检测到';

  @override
  String get aboutVersion => '版本';

  @override
  String get backPressAgainToExit => '再按一次返回键退出';

  @override
  String get playerHudHint => '←/→ 快进/后退  ·  ↑/↓ 切换剧集  ·  OK 控制  ·  返回 隐藏';

  @override
  String playerEpisodeBanner(int current, int total) {
    return '第 $current / $total 集';
  }

  @override
  String get mobilePip => '画中画';

  @override
  String get mobileAutoPip => '退出时自动开启画中画';

  @override
  String get mobileAutoPipHint => '播放时返回主屏幕自动悬浮播放';

  @override
  String get mobileSpeedBoostBadge => '2.0× 倍速播放中';

  @override
  String get mobileMute => '静音';

  @override
  String get mobileUnmute => '取消静音';

  @override
  String get mobileDetails => '详情';

  @override
  String get mobileOpenAuthApp => '在红果 App 中授权登录';

  @override
  String get mobileSaveQr => '保存二维码到相册';

  @override
  String get mobileCopyAuthLink => '复制授权链接';

  @override
  String get mobileQrSaved => '二维码已保存到相册';

  @override
  String get mobileLinkCopied => '链接已复制';

  @override
  String get mobileAccountLogoutConfirm => '退出登录不会删除本机收藏和观看历史。';

  @override
  String get mobileClearSearchHistory => '清空搜索记录';

  @override
  String get mobileDelete => '删除';

  @override
  String get mobileSwipeNextHint => '上滑切换下一集';

  @override
  String get mobileDiagnosticsOsVersion => '系统版本';

  @override
  String mobileEpisodeShort(int n) {
    return '第 $n 集';
  }

  @override
  String get mobileSeason => '季';

  @override
  String get mobileGlass => '玻璃';

  @override
  String get mobileHomeAutoplay => '首页自动播放';

  @override
  String get mobileQualityAuto => '自动';

  @override
  String get mobilePlayerShowControls => '显示控制栏';

  @override
  String get mobilePlayerHideControls => '隐藏控制栏';

  @override
  String get settingsPlayerBackend => '播放器内核';

  @override
  String get playerBackendExo => 'ExoPlayer';

  @override
  String get playerBackendMpv => 'MPV';

  @override
  String get settingsDecodeMode => '视频解码';

  @override
  String get decodeModeAuto => '自动';

  @override
  String get decodeModeHardware => '硬解';

  @override
  String get decodeModeSoftware => '软解';

  @override
  String get decodeModeHint => '自动模式优先硬解，失败时自动回退软解。';

  @override
  String get playerActiveDecoder => '当前解码器';
}
