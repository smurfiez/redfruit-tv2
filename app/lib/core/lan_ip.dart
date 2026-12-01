// SPDX-License-Identifier: GPL-3.0-only
// Resolves the TV's private-LAN IPv4 address for the phone-input QR session.

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The first RFC1918 IPv4 address of this device, or `null` when there is none.
///
/// The phone-input server binds a LAN socket, so loopback, link-local and
/// public addresses are useless: only 10/8, 172.16/12 and 192.168/16 are
/// accepted. Every platform failure degrades to `null`, which the search
/// screen renders as "no local network address" instead of crashing.
Future<String?> resolveLanIpv4() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        if (isPrivateLanIpv4(address.address)) {
          return address.address;
        }
      }
    }
  } catch (_) {
    return null;
  }
  return null;
}

/// Whether [address] is a dotted-quad IPv4 literal inside an RFC1918 range.
bool isPrivateLanIpv4(String address) {
  final parts = address.split('.');
  if (parts.length != 4) return false;
  final octets = <int>[];
  for (final part in parts) {
    if (part.isEmpty) return false;
    final value = int.tryParse(part);
    if (value == null || value < 0 || value > 255) return false;
    octets.add(value);
  }
  if (octets[0] == 10) return true;
  if (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31) return true;
  if (octets[0] == 192 && octets[1] == 168) return true;
  return false;
}

/// Overridable seam so widget tests never touch the host's interfaces.
final lanIpv4Provider = FutureProvider<String?>((ref) => resolveLanIpv4());
