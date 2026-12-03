// SPDX-License-Identifier: GPL-3.0-only

import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // Native playback / utility channels are registered after the pub plugins so
    // the codec probe and AVPlayer channels own their names.
    if let registrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "RedfruitNativePlugins"
    ) {
      AVPlayerPlugin.register(with: registrar)
      IosUtilsPlugin.register(with: registrar)
    }
  }
}
