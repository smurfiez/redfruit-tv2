// SPDX-License-Identifier: GPL-3.0-only
// Hardware media key mapping for Android TV remotes (plan §5.4).

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/focus/remote_key_handler.dart';

void main() {
  group('remoteActionFor media keys', () {
    test('mediaPlayPause maps to playPause', () {
      expect(
        remoteActionFor(LogicalKeyboardKey.mediaPlayPause),
        RemoteAction.playPause,
      );
    });

    test('mediaPlay maps to play', () {
      expect(
        remoteActionFor(LogicalKeyboardKey.mediaPlay),
        RemoteAction.play,
      );
    });

    test('mediaPause maps to pause', () {
      expect(
        remoteActionFor(LogicalKeyboardKey.mediaPause),
        RemoteAction.pause,
      );
    });

    test('mediaFastForward maps to fastForward', () {
      expect(
        remoteActionFor(LogicalKeyboardKey.mediaFastForward),
        RemoteAction.fastForward,
      );
    });

    test('mediaRewind maps to rewind', () {
      expect(
        remoteActionFor(LogicalKeyboardKey.mediaRewind),
        RemoteAction.rewind,
      );
    });

    test('mediaTrackNext maps to nextTrack', () {
      expect(
        remoteActionFor(LogicalKeyboardKey.mediaTrackNext),
        RemoteAction.nextTrack,
      );
    });

    test('channelDown maps to nextTrack (Android TV alias)', () {
      expect(
        remoteActionFor(LogicalKeyboardKey.channelDown),
        RemoteAction.nextTrack,
      );
    });

    test('mediaTrackPrevious maps to prevTrack', () {
      expect(
        remoteActionFor(LogicalKeyboardKey.mediaTrackPrevious),
        RemoteAction.prevTrack,
      );
    });

    test('channelUp maps to prevTrack (Android TV alias)', () {
      expect(
        remoteActionFor(LogicalKeyboardKey.channelUp),
        RemoteAction.prevTrack,
      );
    });
  });

  group('remoteActionFor media keys under text input', () {
    // Media keys must keep working even while a text field is focused; only
    // backspace is suppressed there.
    test('media keys survive textInput mode', () {
      const textInput = true;
      expect(
        remoteActionFor(LogicalKeyboardKey.mediaPlayPause, textInput: textInput),
        RemoteAction.playPause,
      );
      expect(
        remoteActionFor(LogicalKeyboardKey.channelDown, textInput: textInput),
        RemoteAction.nextTrack,
      );
      expect(
        remoteActionFor(LogicalKeyboardKey.channelUp, textInput: textInput),
        RemoteAction.prevTrack,
      );
    });
  });

  group('remoteActionFor non-media keys unaffected', () {
    test('channel codes do not collide with navigation', () {
      expect(
        remoteActionFor(LogicalKeyboardKey.arrowUp),
        RemoteAction.up,
      );
      expect(
        remoteActionFor(LogicalKeyboardKey.arrowDown),
        RemoteAction.down,
      );
      expect(
        remoteActionFor(LogicalKeyboardKey.channelDown),
        isNot(RemoteAction.down),
      );
      expect(
        remoteActionFor(LogicalKeyboardKey.channelUp),
        isNot(RemoteAction.up),
      );
    });

    test('unknown keys stay null', () {
      expect(remoteActionFor(LogicalKeyboardKey.mediaRecord), isNull);
      expect(remoteActionFor(LogicalKeyboardKey.mediaStop), isNull);
      expect(remoteActionFor(LogicalKeyboardKey.f5), isNull);
    });
  });
}
