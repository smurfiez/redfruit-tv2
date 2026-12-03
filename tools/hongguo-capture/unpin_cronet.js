// ttNet/Cronet unpinning hook — makes the app accept the mitmproxy CA that is
// already injected into the system store (Android 15 APEX cacerts bind mount).
// Attach AFTER the gadget's on_load:wait releases: start the frida client
// first, then launch the app.
// Usage: frida -H 127.0.0.1:27042 -n <package> -l unpin_cronet.js
'use strict';

// BoringSSL custom-verify callback: enum ssl_verify_result_t (*)(SSL *ssl,
// uint8_t *out_alert). ssl_verify_ok == 0. Kept as a global so the callback
// stays alive for the life of the session.
const okStub = new NativeCallback(function (ssl, outAlert) {
  return 0; // ssl_verify_ok
}, 'int', ['pointer', 'pointer']);

function unpinModule(name) {
  const m = Process.findModuleByName(name);
  if (!m) return 0;
  console.log('[*] found ' + name + ' base=' + m.base + ' size=' + m.size);
  const fns = ['SSL_CTX_set_custom_verify', 'SSL_set_custom_verify'];
  let patched = 0;
  for (const fn of fns) {
    const addr = Module.findExportByName(name, fn);
    if (!addr) { console.log('[!] ' + fn + ' not exported by ' + name); continue; }
    // Both take (ctx_or_ssl, mode, callback[, arg?]) — callback is arg 2.
    // Swap it for the always-ok stub; the original function still runs.
    Interceptor.attach(addr, {
      onEnter(args) {
        args[2] = okStub;
      }
    });
    console.log('[+] ' + fn + ' hooked @ ' + addr + ' in ' + name);
    patched++;
  }
  return patched;
}

let done = false;
for (const l of ['libsscronet.so', 'libcronet.so', 'libcronet.10.so']) {
  if (unpinModule(l) > 0) { done = true; break; }
}

if (!done) {
  console.log('[*] cronet lib not loaded yet — installing a dlopen guard');
  // Cronet loads lazily; hook android_dlopen_ext so the pin hook lands the
  // moment the library is mapped.
  const dlopen = Module.findExportByName(null, 'android_dlopen_ext');
  const targets = ['libsscronet.so', 'libcronet.so', 'libcronet.10.so'];
  Interceptor.attach(dlopen, {
    onEnter(args) {
      const path = args[0].readCString();
      if (path && targets.some(function (t) { return path.indexOf(t) !== -1; })) {
        console.log('[*] dlopen(' + path + ') — hooking after load');
        this.hit = true;
      }
    },
    onLeave() {
      if (this.hit && !done) {
        for (const l of targets) {
          if (unpinModule(l) > 0) { done = true; break; }
        }
      }
    }
  });
}

console.log(done ? '[*] unpinning active' : '[*] waiting for cronet to load (dlopen guard active)');
