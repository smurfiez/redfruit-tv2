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
  String get actionRelatedWorks => 'More Like This';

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

  @override
  String get commonCancel => 'Cancel';

  @override
  String get commonConfirm => 'Confirm';

  @override
  String get commonOn => 'On';

  @override
  String get commonOff => 'Off';

  @override
  String get commonLoading => 'Loading…';

  @override
  String get commonLoadMore => 'Load more';

  @override
  String get commonEmpty => 'Nothing here';

  @override
  String get commonSignIn => 'Sign in';

  @override
  String get commonClear => 'Clear';

  @override
  String get commonClose => 'Close';

  @override
  String get commonRefresh => 'Refresh';

  @override
  String get homePlayEp1 => 'Play Ep 1';

  @override
  String get homeUnfavorite => 'Remove Favorite';

  @override
  String get homeLoadingNextBatch => 'Loading next batch…';

  @override
  String actionRelatedCount(int n) {
    return 'More Like This ($n)';
  }

  @override
  String detailSeasonNumber(int n) {
    return 'Season $n';
  }

  @override
  String homeFavoritedToast(String title) {
    return 'Added to Favorites · $title';
  }

  @override
  String homeUnfavoritedToast(String title) {
    return 'Removed from Favorites · $title';
  }

  @override
  String get discoverTagUnmatched => 'No filter for this tag — showing search';

  @override
  String get discoverFilters => 'Filters';

  @override
  String get discoverAll => 'All';

  @override
  String get discoverHideFilters => 'Hide Filters';

  @override
  String get discoverShowFilters => 'Show Filters';

  @override
  String get discoverReset => 'Reset';

  @override
  String get discoverAllTypes => 'All Types';

  @override
  String get searchPlaceholder => 'Search dramas';

  @override
  String get searchRecent => 'Recent searches';

  @override
  String get searchEmptyTitle => 'No results found';

  @override
  String get searchEmptyBody => 'Try a different keyword';

  @override
  String get searchExploreHome => 'Explore Home';

  @override
  String get searchSpace => 'Space';

  @override
  String get searchBackspace => 'Backspace';

  @override
  String get searchPhoneTitle => 'Search on your phone';

  @override
  String get searchPhoneHint =>
      'Scan on the same Wi-Fi — pick a series and it plays on this TV';

  @override
  String get searchPhoneUnavailable => 'No local network address detected';

  @override
  String get rankingHot => 'Hot Drama';

  @override
  String get rankingNew => 'New Drama';

  @override
  String get rankingSoaring => 'Soaring';

  @override
  String get rankingComic => 'Comic Drama';

  @override
  String get rankingBoardAll => 'Overall';

  @override
  String get rankingBoardReal => 'Live Action';

  @override
  String get rankingBoardComic => 'Comic Drama';

  @override
  String get rankingBoardAi => 'AI Drama';

  @override
  String detailTotalEpisodes(int n) {
    return '$n episodes';
  }

  @override
  String get detailSynopsis => 'Synopsis';

  @override
  String detailProducer(String name) {
    return 'Producer: $name';
  }

  @override
  String get detailReserve => 'Reserve';

  @override
  String get detailReserved => 'Reserved';

  @override
  String get detailSignInToReserve => 'Sign in to Reserve';

  @override
  String get detailUpcoming => 'Upcoming';

  @override
  String get detailFullTitle => 'Full Title';

  @override
  String get playerComments => 'Comments';

  @override
  String get playerDanmakuSettings => 'Danmaku Settings';

  @override
  String get playerMoreSettings => 'More Settings';

  @override
  String get playerBackToEpisodes => 'Back to Episodes';

  @override
  String get playerSwitchQuality => 'Switch Quality';

  @override
  String get playerSleepTimer => 'Sleep Timer';

  @override
  String get playerSleepOff => 'Off';

  @override
  String get playerAspect => 'Aspect';

  @override
  String get playerRotation => 'Rotation';

  @override
  String get playerAutoDowngrade => 'Auto-Downgrade Quality';

  @override
  String get playerPersistentProgress => 'Persistent Progress Strip';

  @override
  String get playerCrossSeason => 'Cross-Season Auto-Play';

  @override
  String get playerDanmakuOpacity => 'Opacity';

  @override
  String get playerDanmakuFontScale => 'Font Size';

  @override
  String get playerDanmakuLanes => 'Max Lanes';

  @override
  String get accountSignInTitle => 'Sign in with QR';

  @override
  String get accountSignOut => 'Sign Out';

  @override
  String get accountWaitingScan => 'Waiting for scan…';

  @override
  String get accountScanned => 'Scanned — confirm on phone';

  @override
  String get accountExpired => 'QR Expired';

  @override
  String get accountRefreshQr => 'Refresh QR';

  @override
  String get accountScanInstructions => 'Open Hongguo App → Scan';

  @override
  String get accountCloudNotProvisioned =>
      'Cloud sync is not set up for this account yet. Log in once in the official Hongguo app first, then try again.';

  @override
  String get accountLogoutConfirm =>
      'Your local favorites and watch history on this TV will not be deleted.';

  @override
  String get libraryLocal => 'Local';

  @override
  String get libraryAccountTab => 'Account';

  @override
  String get libraryFavorites => 'Favorites';

  @override
  String get libraryWatchHistory => 'Watch History';

  @override
  String get libraryCloudHistory => 'Cloud History';

  @override
  String get libraryReservations => 'Reservations';

  @override
  String get libraryOnline => 'Online';

  @override
  String get libraryUpcoming => 'Upcoming';

  @override
  String get librarySignInPrompt =>
      'Sign in to sync cloud favorites and watch history';

  @override
  String get libraryResumeBadge => 'Resume';

  @override
  String get libraryEmpty => 'Nothing here yet';

  @override
  String get settingsLanguage => 'Language';

  @override
  String get settingsSearch => 'Search';

  @override
  String get settingsSearchSystemIme => 'Use Built-in Keyboard (IME)';

  @override
  String get settingsSearchSystemImeHint =>
      'Use the TV\'s system keyboard instead of the on-screen A–Z pad so you can type Chinese or use voice input.';

  @override
  String get settingsStorageCache => 'Storage & Cache';

  @override
  String get settingsAbout => 'About';

  @override
  String get settingsFollowSystem => 'Follow System';

  @override
  String get settingsChinese => '中文';

  @override
  String get settingsEnglish => 'English';

  @override
  String get diagnosticsApiLevel => 'Android API';

  @override
  String get diagnosticsCpuAbi => 'CPU ABI';

  @override
  String get diagnosticsPlayerBackend => 'Player Backend';

  @override
  String get diagnosticsDecoders => 'Hardware Decoders';

  @override
  String get diagnosticsIdentity => 'Device Identity';

  @override
  String get diagnosticsReregister => 'Re-register Identity';

  @override
  String get diagnosticsImageCache => 'Image Cache';

  @override
  String get diagnosticsClearCache => 'Clear Cache';

  @override
  String get diagnosticsCoverCache => 'Cover Cache';

  @override
  String get diagnosticsClearCoverCache => 'Clear Cover Cache';

  @override
  String get diagnosticsHealthProbe => 'Run Health Probe';

  @override
  String get diagnosticsLogs => 'Logs';

  @override
  String get diagnosticsNotDetected => 'Not detected';

  @override
  String get aboutVersion => 'Version';

  @override
  String get backPressAgainToExit => 'Press Back again to exit';

  @override
  String get playerHudHint =>
      '←/→ Seek  ·  ↑/↓ Episode  ·  OK Controls  ·  Back Close';

  @override
  String playerEpisodeBanner(int current, int total) {
    return 'Ep $current / $total';
  }

  @override
  String get mobilePip => 'Picture in Picture';

  @override
  String get mobileAutoPip => 'Auto Picture in Picture';

  @override
  String get mobileAutoPipHint =>
      'Automatically start PiP when swiping Home during playback';

  @override
  String get mobileSpeedBoostBadge => '2.0× Speed';

  @override
  String get mobileMute => 'Mute';

  @override
  String get mobileUnmute => 'Unmute';

  @override
  String get mobileDetails => 'Details';

  @override
  String get mobileOpenAuthApp => 'Open in Hongguo App';

  @override
  String get mobileSaveQr => 'Save QR to Photos';

  @override
  String get mobileCopyAuthLink => 'Copy Auth Link';

  @override
  String get mobileQrSaved => 'QR code saved to Photos';

  @override
  String get mobileLinkCopied => 'Link copied';

  @override
  String get mobileAccountLogoutConfirm =>
      'Your local favorites and watch history on this device will not be deleted.';

  @override
  String get mobileClearSearchHistory => 'Clear History';

  @override
  String get mobileDelete => 'Delete';

  @override
  String get mobileSwipeNextHint => 'Swipe up for next episode';

  @override
  String get mobileDiagnosticsOsVersion => 'OS Version';

  @override
  String mobileEpisodeShort(int n) {
    return 'Ep $n';
  }

  @override
  String get mobileSeason => 'Season';

  @override
  String get mobileGlass => 'Glass';

  @override
  String get mobileHomeAutoplay => 'Home Autoplay';

  @override
  String get mobileQualityAuto => 'Auto';

  @override
  String get mobilePlayerShowControls => 'Show controls';

  @override
  String get mobilePlayerHideControls => 'Hide controls';

  @override
  String get settingsPlayerBackend => 'Player Engine';

  @override
  String get playerBackendExo => 'ExoPlayer';

  @override
  String get playerBackendMpv => 'MPV';

  @override
  String get settingsDecodeMode => 'Video Decoding';

  @override
  String get decodeModeAuto => 'Auto';

  @override
  String get decodeModeHardware => 'Hardware';

  @override
  String get decodeModeSoftware => 'Software';

  @override
  String get decodeModeHint =>
      'Auto prefers hardware decoding and falls back to software on failure.';

  @override
  String get playerActiveDecoder => 'Active Decoder';
}
