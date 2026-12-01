// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'Redfruit TV';

  @override
  String get navHome => 'Home';

  @override
  String get navDiscover => 'Discover';

  @override
  String get navRankings => 'Rankings';

  @override
  String get navSearch => 'Search';

  @override
  String get navLibrary => 'Library';

  @override
  String get navAccount => 'Account';

  @override
  String get navSettings => 'Settings';

  @override
  String actionContinueEp(int n) {
    return 'Continue Ep $n';
  }

  @override
  String get actionEpisodes => 'Episodes';

  @override
  String get actionJumpToEpisode => 'Jump to Episode';

  @override
  String get actionFavorite => 'Favorite';

  @override
  String get actionRelatedSeasons => 'Related Seasons';

  @override
  String get actionProducerWorks => 'Producer Works';

  @override
  String get actionViewFullTitle => 'View Full Title';

  @override
  String get actionScanToSearch => 'Scan with Phone to Search';

  @override
  String get actionScanWithApp => 'Scan with Hongguo App';

  @override
  String get playerPlay => 'Play';

  @override
  String get playerPause => 'Pause';

  @override
  String get playerReplay10 => 'Replay 10 seconds';

  @override
  String get playerForward10 => 'Forward 10 seconds';

  @override
  String get playerNextEpisode => 'Next episode';

  @override
  String get playerPrevEpisode => 'Previous episode';

  @override
  String get playerSpeed => 'Speed';

  @override
  String get playerQuality => 'Quality';

  @override
  String get errorTitle => 'Something went wrong';

  @override
  String get errorRetry => 'Retry';

  @override
  String get errorDetails => 'Error Details';

  @override
  String get themeMidnight => 'Midnight';

  @override
  String get themeDaylight => 'Daylight';

  @override
  String get themeWarmPaper => 'Warm Paper';

  @override
  String get themeForest => 'Forest';

  @override
  String get themeDeepSea => 'Deep Sea';

  @override
  String get glassLiquid => 'Liquid Glass';

  @override
  String get glassFrosted => 'Frosted (battery saver)';

  @override
  String get glassHighContrast => 'High Contrast';

  @override
  String get settingsAppearance => 'Appearance';

  @override
  String get settingsPlayback => 'Playback';

  @override
  String get settingsDanmaku => 'Danmaku';

  @override
  String get settingsDiagnostics => 'Diagnostics';

  @override
  String get diagnosticsDeviceId => 'Device ID';

  @override
  String get diagnosticsAppVersion => 'App version';

  @override
  String get diagnosticsCacheSize => 'Cache size';

  @override
  String get disclaimer =>
      'This is an unofficial client. All content remains the property of its rights holders.';
}
