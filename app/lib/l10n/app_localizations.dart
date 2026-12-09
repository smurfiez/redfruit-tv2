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

  /// No description provided for @actionRelatedWorks.
  ///
  /// In zh, this message translates to:
  /// **'相关推荐'**
  String get actionRelatedWorks;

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

  /// No description provided for @commonCancel.
  ///
  /// In zh, this message translates to:
  /// **'取消'**
  String get commonCancel;

  /// No description provided for @commonConfirm.
  ///
  /// In zh, this message translates to:
  /// **'确定'**
  String get commonConfirm;

  /// No description provided for @commonOn.
  ///
  /// In zh, this message translates to:
  /// **'开'**
  String get commonOn;

  /// No description provided for @commonOff.
  ///
  /// In zh, this message translates to:
  /// **'关'**
  String get commonOff;

  /// No description provided for @commonLoading.
  ///
  /// In zh, this message translates to:
  /// **'加载中…'**
  String get commonLoading;

  /// No description provided for @commonLoadMore.
  ///
  /// In zh, this message translates to:
  /// **'加载更多'**
  String get commonLoadMore;

  /// No description provided for @commonEmpty.
  ///
  /// In zh, this message translates to:
  /// **'暂无内容'**
  String get commonEmpty;

  /// No description provided for @commonSignIn.
  ///
  /// In zh, this message translates to:
  /// **'登录'**
  String get commonSignIn;

  /// No description provided for @commonClear.
  ///
  /// In zh, this message translates to:
  /// **'清除'**
  String get commonClear;

  /// No description provided for @commonClose.
  ///
  /// In zh, this message translates to:
  /// **'关闭'**
  String get commonClose;

  /// No description provided for @commonRefresh.
  ///
  /// In zh, this message translates to:
  /// **'刷新'**
  String get commonRefresh;

  /// No description provided for @homePlayEp1.
  ///
  /// In zh, this message translates to:
  /// **'播放第 1 集'**
  String get homePlayEp1;

  /// No description provided for @homeUnfavorite.
  ///
  /// In zh, this message translates to:
  /// **'取消收藏'**
  String get homeUnfavorite;

  /// No description provided for @homeLoadingNextBatch.
  ///
  /// In zh, this message translates to:
  /// **'正在加载下一批剧集…'**
  String get homeLoadingNextBatch;

  /// No description provided for @actionRelatedCount.
  ///
  /// In zh, this message translates to:
  /// **'相关推荐（{n}）'**
  String actionRelatedCount(int n);

  /// No description provided for @detailSeasonNumber.
  ///
  /// In zh, this message translates to:
  /// **'第 {n} 季'**
  String detailSeasonNumber(int n);

  /// No description provided for @homeFavoritedToast.
  ///
  /// In zh, this message translates to:
  /// **'已收藏 · {title}'**
  String homeFavoritedToast(String title);

  /// No description provided for @homeUnfavoritedToast.
  ///
  /// In zh, this message translates to:
  /// **'已取消收藏 · {title}'**
  String homeUnfavoritedToast(String title);

  /// No description provided for @discoverTagUnmatched.
  ///
  /// In zh, this message translates to:
  /// **'该标签暂无筛选，已转到搜索'**
  String get discoverTagUnmatched;

  /// No description provided for @discoverFilters.
  ///
  /// In zh, this message translates to:
  /// **'筛选'**
  String get discoverFilters;

  /// No description provided for @discoverAll.
  ///
  /// In zh, this message translates to:
  /// **'全部'**
  String get discoverAll;

  /// No description provided for @discoverHideFilters.
  ///
  /// In zh, this message translates to:
  /// **'收起筛选'**
  String get discoverHideFilters;

  /// No description provided for @discoverShowFilters.
  ///
  /// In zh, this message translates to:
  /// **'展开筛选'**
  String get discoverShowFilters;

  /// No description provided for @discoverReset.
  ///
  /// In zh, this message translates to:
  /// **'重置'**
  String get discoverReset;

  /// No description provided for @discoverAllTypes.
  ///
  /// In zh, this message translates to:
  /// **'全部类型'**
  String get discoverAllTypes;

  /// No description provided for @searchPlaceholder.
  ///
  /// In zh, this message translates to:
  /// **'搜索剧名'**
  String get searchPlaceholder;

  /// No description provided for @searchRecent.
  ///
  /// In zh, this message translates to:
  /// **'最近搜索'**
  String get searchRecent;

  /// No description provided for @searchEmptyTitle.
  ///
  /// In zh, this message translates to:
  /// **'没有找到相关内容'**
  String get searchEmptyTitle;

  /// No description provided for @searchEmptyBody.
  ///
  /// In zh, this message translates to:
  /// **'换个关键词试试'**
  String get searchEmptyBody;

  /// No description provided for @searchExploreHome.
  ///
  /// In zh, this message translates to:
  /// **'去首页看看'**
  String get searchExploreHome;

  /// No description provided for @searchSpace.
  ///
  /// In zh, this message translates to:
  /// **'空格'**
  String get searchSpace;

  /// No description provided for @searchBackspace.
  ///
  /// In zh, this message translates to:
  /// **'删除'**
  String get searchBackspace;

  /// No description provided for @searchPhoneTitle.
  ///
  /// In zh, this message translates to:
  /// **'在手机上搜索'**
  String get searchPhoneTitle;

  /// No description provided for @searchPhoneHint.
  ///
  /// In zh, this message translates to:
  /// **'同一 Wi-Fi 下扫码，选好剧集直接在电视上播放'**
  String get searchPhoneHint;

  /// No description provided for @searchPhoneUnavailable.
  ///
  /// In zh, this message translates to:
  /// **'未检测到局域网地址'**
  String get searchPhoneUnavailable;

  /// No description provided for @rankingHot.
  ///
  /// In zh, this message translates to:
  /// **'热播榜'**
  String get rankingHot;

  /// No description provided for @rankingNew.
  ///
  /// In zh, this message translates to:
  /// **'新剧榜'**
  String get rankingNew;

  /// No description provided for @rankingSoaring.
  ///
  /// In zh, this message translates to:
  /// **'飙升榜'**
  String get rankingSoaring;

  /// No description provided for @rankingComic.
  ///
  /// In zh, this message translates to:
  /// **'漫剧榜'**
  String get rankingComic;

  /// No description provided for @rankingBoardAll.
  ///
  /// In zh, this message translates to:
  /// **'综合榜'**
  String get rankingBoardAll;

  /// No description provided for @rankingBoardReal.
  ///
  /// In zh, this message translates to:
  /// **'真人剧榜'**
  String get rankingBoardReal;

  /// No description provided for @rankingBoardComic.
  ///
  /// In zh, this message translates to:
  /// **'漫剧榜'**
  String get rankingBoardComic;

  /// No description provided for @rankingBoardAi.
  ///
  /// In zh, this message translates to:
  /// **'AI 剧榜'**
  String get rankingBoardAi;

  /// No description provided for @detailTotalEpisodes.
  ///
  /// In zh, this message translates to:
  /// **'共 {n} 集'**
  String detailTotalEpisodes(int n);

  /// No description provided for @detailSynopsis.
  ///
  /// In zh, this message translates to:
  /// **'简介'**
  String get detailSynopsis;

  /// No description provided for @detailProducer.
  ///
  /// In zh, this message translates to:
  /// **'出品方：{name}'**
  String detailProducer(String name);

  /// No description provided for @detailReserve.
  ///
  /// In zh, this message translates to:
  /// **'预约'**
  String get detailReserve;

  /// No description provided for @detailReserved.
  ///
  /// In zh, this message translates to:
  /// **'已预约'**
  String get detailReserved;

  /// No description provided for @detailSignInToReserve.
  ///
  /// In zh, this message translates to:
  /// **'登录后可预约'**
  String get detailSignInToReserve;

  /// No description provided for @detailUpcoming.
  ///
  /// In zh, this message translates to:
  /// **'待上线'**
  String get detailUpcoming;

  /// No description provided for @detailFullTitle.
  ///
  /// In zh, this message translates to:
  /// **'完整标题'**
  String get detailFullTitle;

  /// No description provided for @playerComments.
  ///
  /// In zh, this message translates to:
  /// **'评论'**
  String get playerComments;

  /// No description provided for @playerDanmakuSettings.
  ///
  /// In zh, this message translates to:
  /// **'弹幕设置'**
  String get playerDanmakuSettings;

  /// No description provided for @playerMoreSettings.
  ///
  /// In zh, this message translates to:
  /// **'更多设置'**
  String get playerMoreSettings;

  /// No description provided for @playerBackToEpisodes.
  ///
  /// In zh, this message translates to:
  /// **'返回选集'**
  String get playerBackToEpisodes;

  /// No description provided for @playerSwitchQuality.
  ///
  /// In zh, this message translates to:
  /// **'切换清晰度'**
  String get playerSwitchQuality;

  /// No description provided for @playerSleepTimer.
  ///
  /// In zh, this message translates to:
  /// **'定时关闭'**
  String get playerSleepTimer;

  /// No description provided for @playerSleepOff.
  ///
  /// In zh, this message translates to:
  /// **'关闭'**
  String get playerSleepOff;

  /// No description provided for @playerAspect.
  ///
  /// In zh, this message translates to:
  /// **'画面比例'**
  String get playerAspect;

  /// No description provided for @playerRotation.
  ///
  /// In zh, this message translates to:
  /// **'旋转'**
  String get playerRotation;

  /// No description provided for @playerAutoDowngrade.
  ///
  /// In zh, this message translates to:
  /// **'自动降低清晰度'**
  String get playerAutoDowngrade;

  /// No description provided for @playerPersistentProgress.
  ///
  /// In zh, this message translates to:
  /// **'常驻进度条'**
  String get playerPersistentProgress;

  /// No description provided for @playerCrossSeason.
  ///
  /// In zh, this message translates to:
  /// **'跨季自动播放'**
  String get playerCrossSeason;

  /// No description provided for @playerDanmakuOpacity.
  ///
  /// In zh, this message translates to:
  /// **'不透明度'**
  String get playerDanmakuOpacity;

  /// No description provided for @playerDanmakuFontScale.
  ///
  /// In zh, this message translates to:
  /// **'字号'**
  String get playerDanmakuFontScale;

  /// No description provided for @playerDanmakuLanes.
  ///
  /// In zh, this message translates to:
  /// **'最大轨道'**
  String get playerDanmakuLanes;

  /// No description provided for @accountSignInTitle.
  ///
  /// In zh, this message translates to:
  /// **'扫码登录'**
  String get accountSignInTitle;

  /// No description provided for @accountSignOut.
  ///
  /// In zh, this message translates to:
  /// **'退出登录'**
  String get accountSignOut;

  /// No description provided for @accountWaitingScan.
  ///
  /// In zh, this message translates to:
  /// **'等待扫码…'**
  String get accountWaitingScan;

  /// No description provided for @accountScanned.
  ///
  /// In zh, this message translates to:
  /// **'已扫码，请在手机上确认'**
  String get accountScanned;

  /// No description provided for @accountExpired.
  ///
  /// In zh, this message translates to:
  /// **'二维码已过期'**
  String get accountExpired;

  /// No description provided for @accountRefreshQr.
  ///
  /// In zh, this message translates to:
  /// **'刷新二维码'**
  String get accountRefreshQr;

  /// No description provided for @accountScanInstructions.
  ///
  /// In zh, this message translates to:
  /// **'打开红果 App → 扫一扫'**
  String get accountScanInstructions;

  /// No description provided for @accountCloudNotProvisioned.
  ///
  /// In zh, this message translates to:
  /// **'此账号尚未开通云端同步。请先在红果官方 App 中登录一次，然后重试。'**
  String get accountCloudNotProvisioned;

  /// No description provided for @accountLogoutConfirm.
  ///
  /// In zh, this message translates to:
  /// **'退出后本机的收藏和观看记录不会被删除。'**
  String get accountLogoutConfirm;

  /// No description provided for @libraryLocal.
  ///
  /// In zh, this message translates to:
  /// **'本机'**
  String get libraryLocal;

  /// No description provided for @libraryAccountTab.
  ///
  /// In zh, this message translates to:
  /// **'账户'**
  String get libraryAccountTab;

  /// No description provided for @libraryFavorites.
  ///
  /// In zh, this message translates to:
  /// **'收藏'**
  String get libraryFavorites;

  /// No description provided for @libraryWatchHistory.
  ///
  /// In zh, this message translates to:
  /// **'观看记录'**
  String get libraryWatchHistory;

  /// No description provided for @libraryCloudHistory.
  ///
  /// In zh, this message translates to:
  /// **'云端记录'**
  String get libraryCloudHistory;

  /// No description provided for @libraryReservations.
  ///
  /// In zh, this message translates to:
  /// **'预约'**
  String get libraryReservations;

  /// No description provided for @libraryOnline.
  ///
  /// In zh, this message translates to:
  /// **'已上线'**
  String get libraryOnline;

  /// No description provided for @libraryUpcoming.
  ///
  /// In zh, this message translates to:
  /// **'待上线'**
  String get libraryUpcoming;

  /// No description provided for @librarySignInPrompt.
  ///
  /// In zh, this message translates to:
  /// **'登录后可同步云端收藏与观看记录'**
  String get librarySignInPrompt;

  /// No description provided for @libraryResumeBadge.
  ///
  /// In zh, this message translates to:
  /// **'续看'**
  String get libraryResumeBadge;

  /// No description provided for @libraryEmpty.
  ///
  /// In zh, this message translates to:
  /// **'还没有内容'**
  String get libraryEmpty;

  /// No description provided for @settingsLanguage.
  ///
  /// In zh, this message translates to:
  /// **'语言'**
  String get settingsLanguage;

  /// No description provided for @settingsSearch.
  ///
  /// In zh, this message translates to:
  /// **'搜索'**
  String get settingsSearch;

  /// No description provided for @settingsSearchSystemIme.
  ///
  /// In zh, this message translates to:
  /// **'使用系统输入法'**
  String get settingsSearchSystemIme;

  /// No description provided for @settingsSearchSystemImeHint.
  ///
  /// In zh, this message translates to:
  /// **'使用电视系统输入法替代内置字母键盘，支持中文、拼音和语音输入。'**
  String get settingsSearchSystemImeHint;

  /// No description provided for @settingsStorageCache.
  ///
  /// In zh, this message translates to:
  /// **'存储与缓存'**
  String get settingsStorageCache;

  /// No description provided for @settingsAbout.
  ///
  /// In zh, this message translates to:
  /// **'关于'**
  String get settingsAbout;

  /// No description provided for @settingsFollowSystem.
  ///
  /// In zh, this message translates to:
  /// **'跟随系统'**
  String get settingsFollowSystem;

  /// No description provided for @settingsChinese.
  ///
  /// In zh, this message translates to:
  /// **'中文'**
  String get settingsChinese;

  /// No description provided for @settingsEnglish.
  ///
  /// In zh, this message translates to:
  /// **'English'**
  String get settingsEnglish;

  /// No description provided for @diagnosticsApiLevel.
  ///
  /// In zh, this message translates to:
  /// **'系统版本'**
  String get diagnosticsApiLevel;

  /// No description provided for @diagnosticsCpuAbi.
  ///
  /// In zh, this message translates to:
  /// **'CPU 架构'**
  String get diagnosticsCpuAbi;

  /// No description provided for @diagnosticsPlayerBackend.
  ///
  /// In zh, this message translates to:
  /// **'播放器内核'**
  String get diagnosticsPlayerBackend;

  /// No description provided for @diagnosticsDecoders.
  ///
  /// In zh, this message translates to:
  /// **'硬件解码器'**
  String get diagnosticsDecoders;

  /// No description provided for @diagnosticsIdentity.
  ///
  /// In zh, this message translates to:
  /// **'设备标识'**
  String get diagnosticsIdentity;

  /// No description provided for @diagnosticsReregister.
  ///
  /// In zh, this message translates to:
  /// **'重新注册标识'**
  String get diagnosticsReregister;

  /// No description provided for @diagnosticsImageCache.
  ///
  /// In zh, this message translates to:
  /// **'图片缓存'**
  String get diagnosticsImageCache;

  /// No description provided for @diagnosticsClearCache.
  ///
  /// In zh, this message translates to:
  /// **'清除缓存'**
  String get diagnosticsClearCache;

  /// No description provided for @diagnosticsCoverCache.
  ///
  /// In zh, this message translates to:
  /// **'封面缓存'**
  String get diagnosticsCoverCache;

  /// No description provided for @diagnosticsClearCoverCache.
  ///
  /// In zh, this message translates to:
  /// **'清除封面缓存'**
  String get diagnosticsClearCoverCache;

  /// No description provided for @diagnosticsHealthProbe.
  ///
  /// In zh, this message translates to:
  /// **'运行健康检查'**
  String get diagnosticsHealthProbe;

  /// No description provided for @diagnosticsLogs.
  ///
  /// In zh, this message translates to:
  /// **'日志'**
  String get diagnosticsLogs;

  /// No description provided for @diagnosticsNotDetected.
  ///
  /// In zh, this message translates to:
  /// **'未检测到'**
  String get diagnosticsNotDetected;

  /// No description provided for @aboutVersion.
  ///
  /// In zh, this message translates to:
  /// **'版本'**
  String get aboutVersion;

  /// No description provided for @backPressAgainToExit.
  ///
  /// In zh, this message translates to:
  /// **'再按一次返回键退出'**
  String get backPressAgainToExit;

  /// No description provided for @playerHudHint.
  ///
  /// In zh, this message translates to:
  /// **'←/→ 快进/后退  ·  ↑/↓ 切换剧集  ·  OK 控制  ·  返回 隐藏'**
  String get playerHudHint;

  /// No description provided for @playerEpisodeBanner.
  ///
  /// In zh, this message translates to:
  /// **'第 {current} / {total} 集'**
  String playerEpisodeBanner(int current, int total);

  /// No description provided for @mobilePip.
  ///
  /// In zh, this message translates to:
  /// **'画中画'**
  String get mobilePip;

  /// No description provided for @mobileAutoPip.
  ///
  /// In zh, this message translates to:
  /// **'退出时自动开启画中画'**
  String get mobileAutoPip;

  /// No description provided for @mobileAutoPipHint.
  ///
  /// In zh, this message translates to:
  /// **'播放时返回主屏幕自动悬浮播放'**
  String get mobileAutoPipHint;

  /// No description provided for @mobileSpeedBoostBadge.
  ///
  /// In zh, this message translates to:
  /// **'2.0× 倍速播放中'**
  String get mobileSpeedBoostBadge;

  /// No description provided for @mobileMute.
  ///
  /// In zh, this message translates to:
  /// **'静音'**
  String get mobileMute;

  /// No description provided for @mobileUnmute.
  ///
  /// In zh, this message translates to:
  /// **'取消静音'**
  String get mobileUnmute;

  /// No description provided for @mobileDetails.
  ///
  /// In zh, this message translates to:
  /// **'详情'**
  String get mobileDetails;

  /// No description provided for @mobileOpenAuthApp.
  ///
  /// In zh, this message translates to:
  /// **'在红果 App 中授权登录'**
  String get mobileOpenAuthApp;

  /// No description provided for @mobileSaveQr.
  ///
  /// In zh, this message translates to:
  /// **'保存二维码到相册'**
  String get mobileSaveQr;

  /// No description provided for @mobileCopyAuthLink.
  ///
  /// In zh, this message translates to:
  /// **'复制授权链接'**
  String get mobileCopyAuthLink;

  /// No description provided for @mobileQrSaved.
  ///
  /// In zh, this message translates to:
  /// **'二维码已保存到相册'**
  String get mobileQrSaved;

  /// No description provided for @mobileLinkCopied.
  ///
  /// In zh, this message translates to:
  /// **'链接已复制'**
  String get mobileLinkCopied;

  /// No description provided for @mobileAccountLogoutConfirm.
  ///
  /// In zh, this message translates to:
  /// **'退出登录不会删除本机收藏和观看历史。'**
  String get mobileAccountLogoutConfirm;

  /// No description provided for @mobileClearSearchHistory.
  ///
  /// In zh, this message translates to:
  /// **'清空搜索记录'**
  String get mobileClearSearchHistory;

  /// No description provided for @mobileDelete.
  ///
  /// In zh, this message translates to:
  /// **'删除'**
  String get mobileDelete;

  /// No description provided for @mobileSwipeNextHint.
  ///
  /// In zh, this message translates to:
  /// **'上滑切换下一集'**
  String get mobileSwipeNextHint;

  /// No description provided for @mobileDiagnosticsOsVersion.
  ///
  /// In zh, this message translates to:
  /// **'系统版本'**
  String get mobileDiagnosticsOsVersion;

  /// No description provided for @mobileEpisodeShort.
  ///
  /// In zh, this message translates to:
  /// **'第 {n} 集'**
  String mobileEpisodeShort(int n);

  /// No description provided for @mobileSeason.
  ///
  /// In zh, this message translates to:
  /// **'季'**
  String get mobileSeason;

  /// No description provided for @mobileGlass.
  ///
  /// In zh, this message translates to:
  /// **'玻璃'**
  String get mobileGlass;

  /// No description provided for @mobileHomeAutoplay.
  ///
  /// In zh, this message translates to:
  /// **'首页自动播放'**
  String get mobileHomeAutoplay;

  /// No description provided for @mobileQualityAuto.
  ///
  /// In zh, this message translates to:
  /// **'自动'**
  String get mobileQualityAuto;

  /// No description provided for @mobilePlayerShowControls.
  ///
  /// In zh, this message translates to:
  /// **'显示控制栏'**
  String get mobilePlayerShowControls;

  /// No description provided for @mobilePlayerHideControls.
  ///
  /// In zh, this message translates to:
  /// **'隐藏控制栏'**
  String get mobilePlayerHideControls;

  /// No description provided for @settingsPlayerBackend.
  ///
  /// In zh, this message translates to:
  /// **'播放器内核'**
  String get settingsPlayerBackend;

  /// No description provided for @playerBackendExo.
  ///
  /// In zh, this message translates to:
  /// **'ExoPlayer'**
  String get playerBackendExo;

  /// No description provided for @playerBackendMpv.
  ///
  /// In zh, this message translates to:
  /// **'MPV'**
  String get playerBackendMpv;

  /// No description provided for @settingsDecodeMode.
  ///
  /// In zh, this message translates to:
  /// **'视频解码'**
  String get settingsDecodeMode;

  /// No description provided for @decodeModeAuto.
  ///
  /// In zh, this message translates to:
  /// **'自动'**
  String get decodeModeAuto;

  /// No description provided for @decodeModeHardware.
  ///
  /// In zh, this message translates to:
  /// **'硬解'**
  String get decodeModeHardware;

  /// No description provided for @decodeModeSoftware.
  ///
  /// In zh, this message translates to:
  /// **'软解'**
  String get decodeModeSoftware;

  /// No description provided for @decodeModeHint.
  ///
  /// In zh, this message translates to:
  /// **'自动模式优先硬解，失败时自动回退软解。'**
  String get decodeModeHint;

  /// No description provided for @playerActiveDecoder.
  ///
  /// In zh, this message translates to:
  /// **'当前解码器'**
  String get playerActiveDecoder;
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
