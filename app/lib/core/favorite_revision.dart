// SPDX-License-Identifier: GPL-3.0-only
// Revision signal so a favourite toggled in one screen refreshes the others.

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Bumped whenever a screen persists a favourite change.
final favoriteRevisionProvider = StateProvider<int>((ref) => 0);
