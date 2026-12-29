"""Windows CI tests of claw.exe and keycondom.py (see .github/workflows/windows.yml).

Only FAKE values are used. The tests print lengths and yes/no results, never a field value.

    python windows/test_claw.py frames|helper|overlay|e2e|report|step
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
CLAW = ROOT / "claw.exe"            # keycondom.py looks for claw.exe in its own folder
FORM = HERE / "testform.exe"
OUT = ROOT / "out"
FAKE = "fake-KEY-0000-not-real-1234"
WORK = Path(os.environ.get("RUNNER_TEMP", tempfile.gettempdir())) / "kc-test"
QUIET = {"creationflags": 0x08000000}                   # CREATE_NO_WINDOW, as keycondom.py does
DETACHED = {"creationflags": 0x08000000 | 0x00000200}   # and CREATE_NEW_PROCESS_GROUP
failed = []


def check(ok, what):
    print(("PASS: " if ok else "FAIL: ") + what, flush=True)
    if not ok:
        failed.append(what)


def claw(*args, data=None, timeout=30):
    """Run claw.exe as keycondom.py does: stdout and stderr captured through pipes."""
    return subprocess.run([str(CLAW), *args], input=data, capture_output=True, timeout=timeout, **QUIET)


def claw_json(*args, timeout=30):
    r = claw(*args, timeout=timeout)
    if r.returncode != 0:
        print(f"claw {args[0]}: exit {r.returncode}: {r.stderr.decode(errors='replace')[-800:]}")
    try:
        return json.loads(r.stdout.decode("utf-8"))
    except ValueError:
        print(f"claw {args[0]}: no JSON on stdout ({len(r.stdout)} bytes)")
        return None


def shot(name):
    OUT.mkdir(exist_ok=True)
    subprocess.run([str(FORM), "shot", str(OUT / name)], timeout=30)


def start_form():
    WORK.mkdir(parents=True, exist_ok=True)
    lenf, ready = WORK / "target-len.txt", WORK / "ready.txt"
    for f in (lenf, ready):
        f.unlink(missing_ok=True)
    form = subprocess.Popen([str(FORM), str(lenf), str(ready)])
    end = time.time() + 20
    while time.time() < end and not ready.exists():
        time.sleep(0.1)
    time.sleep(0.3)
    print("test window:", ready.read_text() if ready.exists() else "no ready file", flush=True)
    return form, lenf


def target_len(lenf, want, wait=5.0):
    end, got = time.time() + wait, None
    while time.time() < end:
        try:
            got = int(lenf.read_text().strip() or "0")
        except (OSError, ValueError):
            got = None
        if got == want:
            break
        time.sleep(0.1)
    return got


def by_label(fields, label):
    for f in fields:
        if label.lower() in f["label"].lower():
            return f
    return None


def send(spool, op, **kw):
    """A spool command, written as keycondom.py writes it."""
    cid = str(time.time_ns())
    tmp = spool / "in" / f".{cid}.tmp"
    tmp.write_text(json.dumps({"id": cid, "op": op, **kw}))
    os.replace(tmp, spool / "in" / f"{cid}.json")
    return cid


def rect(f):
    return {k: f[k] for k in ("x", "y", "w", "h")}


# ---------------------------------------------------------------- tests

def frames():
    shutil.rmtree(OUT, ignore_errors=True)
    r = claw("frames", str(OUT), timeout=120)
    print(r.stdout.decode(errors="replace").strip(), r.stderr.decode(errors="replace").strip())
    check(r.returncode == 0, "claw frames exits 0")
    for name in ("sheet.png", "close.png"):
        p = OUT / name
        check(p.exists() and p.stat().st_size > 10000, f"{name} is written ({p.stat().st_size if p.exists() else 0} bytes)")


def helper():
    info = claw_json("trust")
    check(info == {"trusted": True}, "trust: {\"trusted\": true}")
    form, lenf = start_form()
    try:
        info = claw_json("rect")
        print("rect:", json.dumps(info))
        check(bool(info) and info.get("trusted") is True and isinstance(info.get("mouse"), dict), "rect: JSON with trusted and mouse")
        check(bool(info) and (info.get("front") or {}).get("pid") == form.pid, "rect: the test window is the front app")
        fields = (claw_json("fields") or {}).get("fields", [])
        print("fields:", json.dumps(fields))
        src, dst = by_label(fields, "Source key"), by_label(fields, "Target key")
        check(src is not None and dst is not None, "fields: lists 'Source key' and 'Target key' by label")
        check(all(FAKE not in json.dumps(f) for f in fields), "fields: no field value in the output")
        check(bool(src) and src["role"] == "AXTextField" and src["editable"] is True, "fields: role AXTextField, editable")

        r = claw("value", "Source key")
        check(r.returncode == 0 and len(r.stdout) == 27, f"value 'Source key': exit {r.returncode}, {len(r.stdout)} bytes (27 expected)")
        check(r.stdout == FAKE.encode(), "value 'Source key': the bytes are the fake key")
        r = claw("value", "No such field")
        check(r.returncode == 3 and r.stdout == b"", f"value of a missing field: exit {r.returncode}, no output")

        probe = "fake-clip-üé-0000"      # non-ASCII text: UTF-8 both ways
        r1 = claw("clipset", data=probe.encode("utf-8"))
        got = claw("clipget").stdout.decode("utf-8")
        check(r1.returncode == 0 and got == probe, "clipset + clipget: round trip with UTF-8")
        claw("clipclear")
        check(claw("clipget").stdout == b"", "clipclear: the clipboard is empty")

        hit = claw_json("focus", "Target key")
        print("focus:", json.dumps(hit))
        check(bool(hit) and hit.get("ok") is True and "Target key" in hit.get("label", ""), "focus 'Target key': ok")
        info = claw_json("rect")
        f = (info or {}).get("focus") or {}
        check("Target key" in f.get("label", "") and f.get("editable") is True, "rect: the focus is on 'Target key', editable")
        claw("clipset", data=FAKE.encode())
        r = claw("pastekey")
        check(r.returncode == 0, "pastekey: exit 0")
        n = target_len(lenf, 27)
        check(n == 27, f"the target field holds {n} characters after Ctrl+V (27 expected)")
        claw("clipclear")

        hit = claw_json("focus", "nothing like this")
        check(bool(hit) and hit.get("ok") is False, "focus of a missing field: ok false")

        anc = claw_json("ancestors", str(os.getpid()))
        print("ancestors:", anc)
        check(isinstance(anc, list) and anc[:1] == [os.getpid()] and os.getppid() in anc, "ancestors: this pid, then its parents")
    finally:
        form.kill()


def overlay():
    home = WORK / "home-overlay"
    shutil.rmtree(home, ignore_errors=True)
    spool = home / "claw"
    for d in ("in", "out"):
        (spool / d).mkdir(parents=True)
    env = dict(os.environ, KEYCONDOM_HOME=str(home))
    form, lenf = start_form()
    daemon = None
    try:
        fields = (claw_json("fields") or {}).get("fields", [])
        src, dst = by_label(fields, "Source key"), by_label(fields, "Target key")
        check(src is not None and dst is not None, "overlay: both fields found")
        if not (src and dst):
            return
        send(spool, "grab", name="t", len=27, **rect(src))
        t0 = time.time()
        daemon = subprocess.Popen([str(CLAW), "daemon"], env=env, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **DETACHED)
        # a burst of screenshots over the grab: pouch, flight, cut, stretch, snap, shake
        for i, at in enumerate((1.0, 2.2, 2.9, 3.4, 4.4, 5.6)):
            time.sleep(max(0, at - (time.time() - t0)))
            shot(f"grab-{i + 1}.png")
            print(f"grab-{i + 1}.png at {time.time() - t0:.2f} s", flush=True)
        shutil.copy(OUT / "grab-4.png", OUT / "grab.png")
        pid = (spool / "pid").read_text().strip() if (spool / "pid").exists() else ""
        check(pid == str(daemon.pid), f"daemon: pid file holds its pid ({pid})")
        cid = send(spool, "put", name="t", len=27, **rect(dst))
        mark, end, seen = spool / "out" / cid, time.time() + 20, None
        while time.time() < end:
            if mark.exists():
                seen = time.time()
                break
            time.sleep(0.02)
        if seen:
            shot("put.png")
        check(seen is not None, f"daemon: the contact file out\\{cid} appears after a put"
              + (f" ({seen - t0:.2f} s after start)" if seen else ""))
        send(spool, "drop", name="t")
        time.sleep(1.4)
        shot("bin.png")
        try:
            code = daemon.wait(timeout=20)
        except subprocess.TimeoutExpired:
            code = None
        check(code == 0, f"daemon: exits with 0 after the drop (exit {code})")
        check(not (spool / "pid").exists(), "daemon: the pid file is removed at exit")
        log = spool / "daemon.log"
        if log.exists():
            print("daemon.log:\n" + log.read_text(errors="replace")[-3000:])
        check(not log.exists(), "daemon: no errors in daemon.log")
    finally:
        if daemon and daemon.poll() is None:
            daemon.kill()
        form.kill()


def e2e():
    """The real flow: keycondom.py grab from one field, paste into the other. claw.exe is next to keycondom.py."""
    home = WORK / "home-e2e"
    shutil.rmtree(home, ignore_errors=True)
    env = dict(os.environ, KEYCONDOM_HOME=str(home))
    env.pop("PUBLIK_APP_TOKEN", None)
    kc = [os.environ["KC_EXE"]] if os.environ.get("KC_EXE") else [sys.executable, str(ROOT / "keycondom.py")]
    form, lenf = start_form()
    try:
        r = subprocess.run(kc + ["fields"], env=env, capture_output=True, text=True, timeout=60)
        print("keycondom fields:", r.returncode, r.stdout.strip(), r.stderr.strip())
        check(r.returncode == 0 and "Source key" in r.stdout and "Target key" in r.stdout, "keycondom fields: lists both")
        r = subprocess.run(kc + ["grab", "t", "--field", "Source key"], env=env, capture_output=True, text=True, timeout=60)
        print("keycondom grab:", r.returncode, r.stdout.strip(), r.stderr.strip())
        check(r.returncode == 0 and "27 characters" in r.stdout and FAKE not in r.stdout + r.stderr,
              "keycondom grab --field 'Source key': exit 0, 27 characters, the key is not in the output")
        time.sleep(2.5)
        shot("e2e-grab.png")
        r = subprocess.run(kc + ["paste", "t", "--field", "Target key", "--burn"], env=env, capture_output=True, text=True, timeout=90)
        print("keycondom paste:", r.returncode, r.stdout.strip(), r.stderr.strip())
        check(r.returncode == 0 and FAKE not in r.stdout + r.stderr, "keycondom paste --field 'Target key' --burn: exit 0, the key is not in the output")
        n = target_len(lenf, 27)
        check(n == 27, f"the target field holds {n} characters (27 expected)")
        check(claw("clipget").stdout == b"", "the clipboard is empty after the paste")
        r = subprocess.run(kc + ["list"], env=env, capture_output=True, text=True, timeout=60)
        check(r.returncode == 0 and "No keys." in r.stdout, "keycondom list: no keys after --burn")
        store = home / "store"
        check(not store.exists() or not any(store.iterdir()), "the store holds no file after --burn")
        shot("e2e-paste.png")
    finally:
        form.kill()


def report():
    """Report a Bug: a person writes and sends. The report holds the text and the lines of the window, and no secret."""
    import ctypes
    import threading
    from http.server import BaseHTTPRequestHandler, HTTPServer
    got = {}

    class Publik(BaseHTTPRequestHandler):       # this computer answers like publik: the real server is never called
        def do_POST(self):
            got.update(path=self.path, body=self.rfile.read(int(self.headers["Content-Length"])).decode("utf-8", "replace"))
            answer = b'{"ok":true,"statusPath":"/reports/test"}'
            self.send_response(200)
            self.send_header("Content-Length", str(len(answer)))
            self.end_headers()
            self.wfile.write(answer)

        def log_message(self, *a):
            pass

    server = HTTPServer(("127.0.0.1", 0), Publik)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    home = WORK / "home-report"
    shutil.rmtree(home, ignore_errors=True)
    (home / "claw").mkdir(parents=True)
    (home / "index.json").write_text(json.dumps({"name-of-a-key": {"created": time.time(), "ttl": 900, "len": 27}}))
    (home / "claw" / "daemon.log").write_text("line-of-a-log\n")
    text = "The animation stops over the field."
    window = subprocess.Popen([str(CLAW), "report", "signin"],
                              env=dict(os.environ, KEYCONDOM_HOME=str(home), PUBLIK_ORIGIN=f"http://127.0.0.1:{server.server_port}"))
    try:
        time.sleep(4)       # the window opens, and the text has the focus
        check(by_label((claw_json("fields") or {}).get("fields", []), "Email (optional)") is not None, "report: the window is the front window")
        claw("clipset", data=text.encode())
        claw("pastekey")
        time.sleep(0.5)
        claw("clipset", data=b"text-of-the-clipboard")
        shot("report.png")
        for key, up in ((0x11, 0), (0x0D, 0), (0x0D, 2), (0x11, 2)):        # Ctrl+Enter sends
            ctypes.windll.user32.keybd_event(key, 0, up, 0)
        end = time.time() + 15
        while time.time() < end and not got:
            time.sleep(0.1)
        time.sleep(1)
        shot("report-sent.png")
        body, version = got.get("body", ""), (ROOT / "VERSION").read_text().strip()
        print(body)
        check(got.get("path") == "/api/report" and f'name="appSlug"\r\n\r\nkey-condom\r\n' in body, "report: it goes to /api/report for key-condom")
        check(f"{text}\n\nKey Condom {version} on Windows " in body and "Pages: Sign in" in body, f"report: the text, then version {version} and the page")
        check(not any(s in body for s in ("name-of-a-key", "line-of-a-log", "text-of-the-clipboard")), "report: no name of a key, no log and no clipboard text")
    finally:
        claw("clipclear")
        window.kill()


def step():
    """The card "Found a bug? Have an idea?": Enter is Got It, it shows one time, and Send Feedback opens the report window."""
    import ctypes

    def press(vk):
        for up in (0, 2):
            ctypes.windll.user32.keybd_event(vk, 0, up, 0)
        time.sleep(0.6)

    def start(name, place, new=True):
        home = WORK / name
        if new:
            shutil.rmtree(home, ignore_errors=True)
        p = subprocess.Popen([str(CLAW), "step", place], env=dict(os.environ, KEYCONDOM_HOME=str(home), PUBLIK_ORIGIN="http://127.0.0.1:9"))
        time.sleep(3)
        return p, home / "feedback-step"

    def ends(p):
        try:
            return p.wait(timeout=8) == 0
        except subprocess.TimeoutExpired:
            p.kill()
            return False

    card, mark = start("home-step", "menu")
    shot("report-step.png")
    check(card.poll() is None and not mark.exists(), "step: the card is open")
    press(0x0D)
    check(ends(card) and mark.exists(), "step: Enter is Got It, and the mark is there")
    card, _ = start("home-step", "menu", new=False)
    check(card.poll() == 0, "step: no card at the second start")
    card, mark = start("home-step-2", "command")
    shot("report-step-command.png")
    press(0x1B)
    check(ends(card) and mark.exists(), "step: Escape closes it, and the mark is there")
    card, mark = start("home-step-3", "menu")
    press(0x09)
    press(0x20)     # Tab, Space: Send Feedback
    time.sleep(3)
    check(mark.exists(), "step: Send Feedback closes the card")
    check(by_label((claw_json("fields") or {}).get("fields", []), "Email (optional)") is not None, "step: the report window is in front")
    shot("report-from-step.png")
    press(0x1B)
    check(ends(card), "step: Escape closes the report window, and the program ends")


if __name__ == "__main__":
    tests = {"frames": frames, "helper": helper, "overlay": overlay, "e2e": e2e, "report": report, "step": step}
    name = sys.argv[1] if len(sys.argv) > 1 else ""
    if name not in tests:
        sys.exit("usage: test_claw.py " + "|".join(tests))
    tests[name]()
    if failed:
        print(f"{len(failed)} check(s) failed:\n  " + "\n  ".join(failed))
        sys.exit(1)
    print("all checks passed")
