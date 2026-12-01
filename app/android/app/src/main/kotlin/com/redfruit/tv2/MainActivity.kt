// SPDX-License-Identifier: GPL-3.0-only
// Host activity: registers the Media3 ExoPlayer plugin with the Flutter engine.

package com.redfruit.tv2

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ExoPlayerPlugin.register(flutterEngine)
    }
}
