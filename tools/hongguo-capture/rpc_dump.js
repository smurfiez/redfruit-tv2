// In-process RPC capture for the Hongguo app — Java layer only, no cronet
// hooks (cronet detects and SIGTRAPs instrumented prologues).
// Captures:
//  1. Every multi-RPC call: path + request object fields
//     (com.bytedance.multi.rpc.core.proxy.b.<init>)
//  2. Final URL + full header set at addSecurityFactor (both variants),
//     where ttNet attaches x-medusa / x-helios / x-khronos / x-ss-stub.
'use strict';

function jstr(o) {
  try { return Java.use('java.lang.String').valueOf(o); } catch (e) { return String(o); }
}

function dumpJavaObject(o) {
  if (o === null || o === undefined) return 'null';
  var out = '';
  var cls = o.getClass();
  out += cls.getName() + ' {\n';
  while (cls && cls.getName() !== 'java.lang.Object') {
    var fields;
    try { fields = cls.getDeclaredFields(); } catch (e) { break; }
    for (var i = 0; i < fields.length; i++) {
      try {
        fields[i].setAccessible(true);
        var v = fields[i].get(o);
        var name = fields[i].getName();
        if (v === null) { out += '  ' + name + ' = null\n'; continue; }
        var t = v.getClass().getName();
        if (t.indexOf('java.lang.String') !== -1 || t.indexOf('java.lang.Integer') !== -1 ||
            t.indexOf('java.lang.Long') !== -1 || t.indexOf('java.lang.Boolean') !== -1 ||
            t === 'int' || t === 'long' || t === 'boolean') {
          out += '  ' + name + ' = ' + jstr(v) + '\n';
        } else {
          out += '  ' + name + ' (' + t + ')\n';
        }
      } catch (e) { /* static or inaccessible */ }
    }
    cls = cls.getSuperclass();
  }
  out += '}';
  return out;
}

function dumpHeaderArray(arr) {
  if (arr === null) return 'null-headers';
  var s = '';
  for (var i = 0; i + 1 < arr.length; i += 2) {
    s += '  ' + arr[i] + ': ' + arr[i + 1] + '\n';
  }
  return s;
}

Java.perform(function () {
  // Bind the class factory to the app's real classloader (the default one
  // only sees the WebView APK — the app loads its own dex via Tinker).
  var bound = false;
  Java.enumerateClassLoaders({
    onMatch: function (loader) {
      if (bound) return;
      try {
        loader.loadClass('com.ttnet.org.chromium.net.impl.CronetUrlRequest');
        Java.classFactory.loader = loader;
        bound = true;
        console.log('[*] bound to classloader: ' + loader);
      } catch (e) { /* not this one */ }
    },
    onComplete: function () { }
  });
  if (!bound) {
    console.log('[!] no classloader could load com.ttnet classes — aborting');
    return;
  }

  // 1. multi-RPC: every request passes through proxy.b's constructor
  try {
    var B = Java.use('com.bytedance.multi.rpc.core.proxy.b');
    B.$init.overloads.forEach(function (ov) {
      ov.implementation = function () {
        try {
          var path = arguments.length > 0 ? jstr(arguments[0]) : '?';
          console.log('=== RPC ' + path);
          for (var i = 1; i < arguments.length; i++) {
            var a = arguments[i];
            if (a !== null && a !== undefined && typeof a === 'object' && !a.$isWrapper && !Array.isArray(a)) {
              try { console.log(dumpJavaObject(a)); } catch (e) { }
            }
          }
        } catch (e) {
          console.log('[rpc dump error] ' + e);
        }
        return ov.apply(this, arguments);
      };
    });
    console.log('[+] proxy.b hooked');
  } catch (e) {
    console.log('[!] proxy.b not found: ' + e);
  }

  // 2. addSecurityFactor — final URL + complete header list
  ['com.ttnet.org.chromium.net.impl.CronetUrlRequest',
   'com.ttnet.org.chromium.net.impl.CronetUrlRequestContext'].forEach(function (clsName) {
    try {
      var C = Java.use(clsName);
      C.addSecurityFactor.overload('java.lang.String', '[Ljava.lang.String;').implementation = function (url, headers) {
        var u = jstr(url);
        if (u.indexOf('video_model') !== -1 || u.indexOf('player') !== -1 || u.indexOf('snssdk') !== -1 || u.indexOf('fqnovel') !== -1) {
          console.log('=== URL ' + u);
          console.log(dumpHeaderArray(headers));
          var out = this.addSecurityFactor(url, headers);
          console.log('--- after security headers:');
          console.log(dumpHeaderArray(out));
          return out;
        }
        return this.addSecurityFactor(url, headers);
      };
      console.log('[+] ' + clsName + '.addSecurityFactor hooked');
    } catch (e) {
      console.log('[!] ' + clsName + ' addSecurityFactor: ' + e);
    }
  });
});
