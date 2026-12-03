import time
import frida

# Persistent capture driver: (re)attaches to the gadget whenever the app is
# (re)started and keeps the hook script loaded. Kill this process to stop.
script_path = "/tmp/hg_gadget/http_dump.js"

with open(script_path) as f:
    src = f.read()

def on_message(message, data):
    print("[msg]", message, flush=True)

while True:
    try:
        device = frida.get_device_manager().add_remote_device("127.0.0.1:27042")
        session = device.attach("Gadget")
        script = session.create_script(src)
        script.on("message", on_message)
        script.load()
        print("[*] attached + script loaded", flush=True)
        # wait until the session dies, then re-attach
        while True:
            time.sleep(2)
            # cheap liveness check
            session.enumerate_pending_exceptions if False else None
    except frida.ProcessNotFoundError:
        time.sleep(0.5)
        continue
    except Exception as e:
        print("[*] session lost (%s) — re-attaching" % e, flush=True)
        time.sleep(1)
        continue
