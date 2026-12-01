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
}
