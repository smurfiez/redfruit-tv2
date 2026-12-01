import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_zh.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('zh'),
  ];

  /// No description provided for @appTitle.
  ///
  /// In zh, this message translates to:
  /// **'红果影院'**
  String get appTitle;

  /// No description provided for @navHome.
  ///
  /// In zh, this message translates to:
  /// **'首页'**
  String get navHome;

  /// No description provided for @navDiscover.
  ///
  /// In zh, this message translates to:
  /// **'发现'**
  String get navDiscover;

  /// No description provided for @navRankings.
  ///
  /// In zh, this message translates to:
  /// **'榜单'**
  String get navRankings;

  /// No description provided for @navSearch.
  ///
  /// In zh, this message translates to:
  /// **'搜索'**
  String get navSearch;

  /// No description provided for @navLibrary.
  ///
  /// In zh, this message translates to:
  /// **'收藏'**
  String get navLibrary;

  /// No description provided for @navAccount.
  ///
  /// In zh, this message translates to:
  /// **'账号'**
  String get navAccount;

  /// No description provided for @navSettings.
  ///
  /// In zh, this message translates to:
  /// **'设置'**
  String get navSettings;

  /// No description provided for @actionContinueEp.
  ///
  /// In zh, this message translates to:
  /// **'继续第 {n} 集'**
  String actionContinueEp(int n);

  /// No description provided for @actionEpisodes.
  ///
  /// In zh, this message translates to:
  /// **'剧集'**
  String get actionEpisodes;

  /// No description provided for @actionJumpToEpisode.
  ///
  /// In zh, this message translates to:
  /// **'跳转剧集'**
  String get actionJumpToEpisode;

  /// No description provided for @actionFavorite.
  ///
  /// In zh, this message translates to:
  /// **'收藏'**
  String get actionFavorite;

  /// No description provided for @actionRelatedSeasons.
  ///
  /// In zh, this message translates to:
  /// **'相关剧集'**
  String get actionRelatedSeasons;

  /// No description provided for @actionProducerWorks.
  ///
  /// In zh, this message translates to:
  /// **'出品方作品'**
  String get actionProducerWorks;

  /// No description provided for @actionViewFullTitle.
  ///
  /// In zh, this message translates to:
  /// **'查看完整标题'**
  String get actionViewFullTitle;

  /// No description provided for @actionScanToSearch.
  ///
  /// In zh, this message translates to:
  /// **'用手机扫码搜索'**
  String get actionScanToSearch;

  /// No description provided for @actionScanWithApp.
  ///
  /// In zh, this message translates to:
  /// **'用红果 App 扫码登录'**
  String get actionScanWithApp;

  /// No description provided for @playerPlay.
  ///
  /// In zh, this message translates to:
  /// **'播放'**
  String get playerPlay;

  /// No description provided for @playerPause.
  ///
  /// In zh, this message translates to:
  /// **'暂停'**
  String get playerPause;

  /// No description provided for @playerReplay10.
  ///
  /// In zh, this message translates to:
  /// **'后退 10 秒'**
  String get playerReplay10;

  /// No description provided for @playerForward10.
  ///
  /// In zh, this message translates to:
  /// **'前进 10 秒'**
  String get playerForward10;

  /// No description provided for @playerNextEpisode.
  ///
  /// In zh, this message translates to:
  /// **'下一集'**
  String get playerNextEpisode;

  /// No description provided for @playerPrevEpisode.
  ///
  /// In zh, this message translates to:
  /// **'上一集'**
  String get playerPrevEpisode;

  /// No description provided for @playerSpeed.
  ///
  /// In zh, this message translates to:
  /// **'倍速'**
  String get playerSpeed;

  /// No description provided for @playerQuality.
  ///
  /// In zh, this message translates to:
  /// **'清晰度'**
  String get playerQuality;

  /// No description provided for @errorTitle.
  ///
  /// In zh, this message translates to:
  /// **'出了点问题'**
  String get errorTitle;

  /// No description provided for @errorRetry.
  ///
  /// In zh, this message translates to:
  /// **'重试'**
  String get errorRetry;

  /// No description provided for @errorDetails.
  ///
  /// In zh, this message translates to:
  /// **'错误详情'**
  String get errorDetails;

  /// No description provided for @themeMidnight.
  ///
  /// In zh, this message translates to:
  /// **'午夜'**
  String get themeMidnight;

  /// No description provided for @themeDaylight.
  ///
  /// In zh, this message translates to:
  /// **'日光'**
  String get themeDaylight;

  /// No description provided for @themeWarmPaper.
  ///
  /// In zh, this message translates to:
  /// **'暖纸'**
  String get themeWarmPaper;

  /// No description provided for @themeForest.
  ///
  /// In zh, this message translates to:
  /// **'森林'**
  String get themeForest;

  /// No description provided for @themeDeepSea.
  ///
  /// In zh, this message translates to:
  /// **'深海'**
  String get themeDeepSea;

  /// No description provided for @glassLiquid.
  ///
  /// In zh, this message translates to:
  /// **'液态玻璃'**
  String get glassLiquid;

  /// No description provided for @glassFrosted.
  ///
  /// In zh, this message translates to:
  /// **'磨砂（省电）'**
  String get glassFrosted;

  /// No description provided for @glassHighContrast.
  ///
  /// In zh, this message translates to:
  /// **'高对比'**
  String get glassHighContrast;

  /// No description provided for @settingsAppearance.
  ///
  /// In zh, this message translates to:
  /// **'外观'**
  String get settingsAppearance;

  /// No description provided for @settingsPlayback.
  ///
  /// In zh, this message translates to:
  /// **'播放'**
  String get settingsPlayback;

  /// No description provided for @settingsDanmaku.
  ///
  /// In zh, this message translates to:
  /// **'弹幕'**
  String get settingsDanmaku;

  /// No description provided for @settingsDiagnostics.
  ///
  /// In zh, this message translates to:
  /// **'诊断'**
  String get settingsDiagnostics;

  /// No description provided for @diagnosticsDeviceId.
  ///
  /// In zh, this message translates to:
  /// **'设备 ID'**
  String get diagnosticsDeviceId;

  /// No description provided for @diagnosticsAppVersion.
  ///
  /// In zh, this message translates to:
  /// **'应用版本'**
  String get diagnosticsAppVersion;

  /// No description provided for @diagnosticsCacheSize.
  ///
  /// In zh, this message translates to:
  /// **'缓存大小'**
  String get diagnosticsCacheSize;

  /// No description provided for @disclaimer.
  ///
  /// In zh, this message translates to:
  /// **'本应用为非官方客户端，所有内容版权归原作者所有。'**
  String get disclaimer;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'zh'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'zh':
      return AppLocalizationsZh();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
