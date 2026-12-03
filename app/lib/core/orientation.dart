// SPDX-License-Identifier: GPL-3.0-only
// The single portrait policy for the phone UI.
//
// `Info.plist` advertises landscape so a future full-screen player can opt in,
// but the catalog/reels/grids are portrait-calibrated. Both `main()` and the
// player restore this exact list so the two sites cannot drift.

import 'package:flutter/services.dart';

const List<DeviceOrientation> mobilePortraitOrientations = <DeviceOrientation>[
  DeviceOrientation.portraitUp,
  DeviceOrientation.portraitDown,
];
