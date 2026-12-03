// SPDX-License-Identifier: GPL-3.0-only
// The two iOS-only utilities the phone account page needs. Implemented as a
// plain MethodChannel (see `ios/Runner/IosUtilsPlugin.swift`) so widget tests
// can mock it and no third-party package is required.

import 'package:flutter/services.dart';

/// Thin seam over `com.redfruit.tv2/ios_utils`.
class MobileIosUtils {
  const MobileIosUtils();

  static const MethodChannel channel = MethodChannel(
    'com.redfruit.tv2/ios_utils',
  );

  /// Opens [url] in the owning external app. `false` when iOS declined.
  Future<bool> openUrl(String url) async {
    try {
      final result = await channel.invokeMethod<bool>(
        'openUrl',
        <String, Object?>{'url': url},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Writes [bytes] (PNG) to the Photo Library. `false` when it failed.
  Future<bool> saveImageToPhotos(Uint8List bytes) async {
    try {
      final result = await channel.invokeMethod<bool>(
        'saveImageToPhotos',
        <String, Object?>{'bytes': bytes},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
