// Capture EVERY ttNet request at the retrofit funnel:
// com.bytedance.ttnet.retrofit.SsRetrofitClient.newSsCall(Request) — Request
// carries url, method, full header list, and the body (TypedOutput).
// Java layer only — cronet untouched (its self-check SIGTRAPs native hooks).
'use strict';

function jstr(o) { return Java.use('java.lang.String').valueOf(o); }

Java.perform(function () {
  var bound = false;
  Java.enumerateClassLoaders({
    onMatch: function (loader) {
      if (bound) return;
      try {
        loader.loadClass('com.bytedance.ttnet.retrofit.SsRetrofitClient');
        Java.classFactory.loader = loader;
        bound = true;
        console.log('[*] bound classloader');
      } catch (e) { }
    },
    onComplete: function () { }
  });
  if (!bound) { console.log('[!] bind failed'); return; }

  var Request = Java.use('com.bytedance.retrofit2.client.Request');
  var Header = Java.use('com.bytedance.retrofit2.client.Header');
  var ListCls = Java.use('java.util.List');
  var headersField = Request.class.getDeclaredField('headers');
  headersField.setAccessible(true);
  var bodyField = Request.class.getDeclaredField('body');
  bodyField.setAccessible(true);
  var requestBodyField = Request.class.getDeclaredField('requestBody');
  requestBodyField.setAccessible(true);

  function dumpRequest(req, idx, url) {
    var interesting = url.indexOf('video_model') !== -1 || url.indexOf('player') !== -1 ||
      url.indexOf('preload') !== -1 || url.indexOf('video_tab') !== -1;
    console.log('=== REQ#' + idx + ' ' + jstr(req.method.value) + ' ' + url);
    try {
      var hs = Java.cast(headersField.get(req), ListCls);
      var it = hs.iterator();
      while (it.hasNext()) {
        var h = Java.cast(it.next(), Header);
        console.log('  H ' + jstr(h.getName()) + ': ' + jstr(h.getValue()));
      }
    } catch (e) { console.log('  (headers fail: ' + e + ')'); }
    if (interesting) {
      try {
        var body = bodyField.get(req);
        if (body !== null) {
          var cls = body.getClass().getName();
          console.log('  BODY class=' + cls);
          var len = 0, baos = Java.use('java.io.ByteArrayOutputStream').$new();
          try {
            var BodyCls = Java.use(cls.replace(/;/g, ''));
            var b = Java.cast(body, BodyCls);
            len = b.length();
            b.writeTo(baos);
          } catch (e2) {
            // fall back to the wrapped origin body
            var origin = body.getOriginBody ? body.getOriginBody() : null;
            if (origin === null) throw e2;
            len = origin.length();
            origin.writeTo(baos);
          }
          console.log('  BODY mime-len=' + len);
          var B64 = Java.use('android.util.Base64');
          console.log('  BODY-B64: ' + jstr(B64.encodeToString(baos.toByteArray(), 2)));
        } else {
          console.log('  BODY: none');
        }
      } catch (e) { console.log('  (body fail: ' + e + ')'); }
      try {
        var rb = requestBodyField.get(req);
        console.log('  requestBody = ' + (rb === null ? 'null' : rb.getClass().getName()));
        if (rb !== null) {
          var buf = Java.use('okio.Buffer').$new();
          rb.writeTo(buf);
          console.log('  REQUEST-BODY: ' + jstr(buf.readUtf8()));
        }
      } catch (e) { console.log('  (requestBody fail: ' + e + ')'); }
    }
  }

  var count = 0;
  var S = Java.use('com.bytedance.ttnet.retrofit.SsRetrofitClient');
  S.newSsCall.overload('com.bytedance.retrofit2.client.Request').implementation = function (req) {
    count++;
    try {
      dumpRequest(req, count, jstr(req.url.value));
    } catch (e) {
      console.log('[req dump error] ' + e);
    }
    return this.newSsCall(req);
  };
  console.log('[+] SsRetrofitClient.newSsCall hooked');
});
