// SPDX-License-Identifier: GPL-3.0-only
// Release-visible diagnostics logging.
//
// Release builds drop `debugPrint` output on Android, so timing evidence for
// the preload/loading investigation is routed to the native `RFLog` logcat
// tag via the ExoPlayer plugin host. Swallows missing-plugin errors so tests
// and backends without the channel stay silent.
import 'package:flutter/services.dart';

class RfLog {
  static const MethodChannel _channel = MethodChannel(
    'com.redfruit.tv2/rf_log',
  );

  static void log(String message) {
    _channel.invokeMethod<void>('log', {'message': message}).catchError(
      (Object _) {},
    );
  }
}
