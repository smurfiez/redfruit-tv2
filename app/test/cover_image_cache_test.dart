// SPDX-License-Identifier: GPL-3.0-only
// Offline unit tests for the shared cover URL cache: only FakeBridge is used.

import 'package:flutter_test/flutter_test.dart';
import 'package:redfruit_tv/core/cover_image_cache.dart';
import 'package:redfruit_tv/core/fake_bridge.dart';

void main() {
  const base = 'https://p3-reading-sign.fqnovelpic.com/novel-pic/abc.jpg';

  test('rotating signatures normalize identically and coalesce to one call',
      () async {
    final bridge = FakeBridge();
    bridge.delays['image_proxy_url'] = const Duration(milliseconds: 20);
    final first =
        '$base?x-expires=111&x-signature=aaa&lk3s=1&x-orig-authkey=k1&width=300';
    final second =
        '$base?x-expires=222&x-signature=bbb&lk3s=2&x-orig-authkey=k2&width=300';

    expect(normalizeCoverUrl(first), '$base?width=300');
    expect(normalizeCoverUrl(first), normalizeCoverUrl(second));

    final resolved = await Future.wait(<Future<String>>[
      CoverImageCache.resolve(bridge, first),
      CoverImageCache.resolve(bridge, second),
    ]);
    expect(resolved[0], resolved[1]);
    expect(bridge.callCount('image_proxy_url'), 1);

    // A later rotation still hits the same cached loopback URL.
    final third =
        '$base?x-expires=333&x-signature=ccc&lk3s=3&x-orig-authkey=k3&width=300';
    expect(await CoverImageCache.resolve(bridge, third), resolved[0]);
    expect(CoverImageCache.peek(bridge, third), resolved[0]);
    expect(bridge.callCount('image_proxy_url'), 1);
  });

  test('non-ephemeral params are preserved and produce distinct entries',
      () async {
    final bridge = FakeBridge();
    final wide = '$base?width=300&height=400';
    final small = '$base?width=640&height=400';
    final signedWide = '$base?x-orig-expires=9&width=300&height=400';
    final signedSmall = '$base?rk3s=9&width=640&height=400';

    expect(normalizeCoverUrl(wide), wide);
    expect(normalizeCoverUrl(small), small);
    expect(normalizeCoverUrl(signedWide), wide);
    expect(normalizeCoverUrl(signedSmall), small);

    final wideUrl = await CoverImageCache.resolve(bridge, wide);
    final smallUrl = await CoverImageCache.resolve(bridge, small);
    expect(wideUrl, isNot(smallUrl));
    expect(await CoverImageCache.resolve(bridge, signedWide), wideUrl);
    expect(await CoverImageCache.resolve(bridge, signedSmall), smallUrl);
    expect(bridge.callCount('image_proxy_url'), 2);
    expect(CoverImageCache.peek(bridge, wide), wideUrl);
    expect(CoverImageCache.peek(bridge, small), smallUrl);
  });

  test('LRU eviction caps entries at 1000', () async {
    final bridge = FakeBridge();
    final urls = List<String>.generate(
      1001,
      (int i) => '$base?keep=$i',
    );
    for (final url in urls.take(1000)) {
      await CoverImageCache.resolve(bridge, url);
    }
    expect(bridge.callCount('image_proxy_url'), 1000);

    // Reading the oldest entry refreshes it, so the next insert evicts #1.
    expect(CoverImageCache.peek(bridge, urls.first), isNotNull);
    await CoverImageCache.resolve(bridge, urls.last);
    expect(bridge.callCount('image_proxy_url'), 1001);
    expect(CoverImageCache.peek(bridge, urls.first), isNotNull);
    expect(CoverImageCache.peek(bridge, urls[1]), isNull);

    await CoverImageCache.resolve(bridge, urls[1]);
    expect(bridge.callCount('image_proxy_url'), 1002);
    expect(CoverImageCache.peek(bridge, urls.first), isNotNull);
    expect(bridge.callCount('image_proxy_url'), 1002);
  });

  test('clear drops the cache for that bridge', () async {
    final bridge = FakeBridge();
    final url = '$base?x-expires=1&width=300';
    final first = await CoverImageCache.resolve(bridge, url);
    expect(CoverImageCache.peek(bridge, url), first);
    expect(bridge.callCount('image_proxy_url'), 1);

    CoverImageCache.clear(bridge);
    expect(CoverImageCache.peek(bridge, url), isNull);
    final second = await CoverImageCache.resolve(bridge, url);
    expect(second, isNotNull);
    expect(bridge.callCount('image_proxy_url'), 2);

    // A fetch already in flight when clear() runs must not repopulate it.
    bridge.delays['image_proxy_url'] = const Duration(milliseconds: 20);
    final racingUrl = '$base?x-expires=999&width=999';
    final racing = CoverImageCache.resolve(bridge, racingUrl);
    CoverImageCache.clear(bridge);
    await racing;
    expect(CoverImageCache.peek(bridge, racingUrl), isNull);
    expect(bridge.callCount('image_proxy_url'), 3);
  });
}
