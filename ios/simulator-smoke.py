#!/usr/bin/env python3
"""Boot an iPhone simulator on a macOS runner, install and launch Emberline, and record evidence.

Run from the ios/ directory after building for the simulator (xcodebuild -sdk iphonesimulator):
    python3 simulator-smoke.py

The app is launched with `-EmberlineSmokeTest 1`. In that mode GameViewController logs whether the web
bundle booted, starts a new game through window.__EMBER__ and logs readiness every two seconds. This
script captures screenshots, the process check, the app log and a summary, and exits non-zero unless the
app process stays up and the game reports ready:true. Evidence files are written to the current directory.

Every command runs headless in its own process group with a hard timeout (the whole group is killed on
timeout), so a stuck `xcrun simctl` command cannot block the job. A fresh simulator device is created for
the run (falling back to an existing one) and a timestamped transcript is appended to simulator-commands.txt
after every command.
"""
import glob
import json
import os
import signal
import subprocess
import sys
import time

BUNDLE_ID = 'com.portcaligo.emberline'
APP_GLOB = 'build-sim/Build/Products/Debug-iphonesimulator/Emberline.app'
SHOT_DELAYS = [10, 12, 15, 20, 20, 15]  # seconds after launch; about 92 s of runtime in the simulator
Q = chr(34)
TRANSCRIPT = 'simulator-commands.txt'


class Result:
    def __init__(self, returncode, stdout, stderr, timed_out, seconds):
        self.returncode = returncode
        self.stdout = stdout
        self.stderr = stderr
        self.timed_out = timed_out
        self.seconds = seconds


def stamp():
    return time.strftime('%H:%M:%S', time.gmtime())


def note(text):
    line = '[' + stamp() + '] ' + text
    with open(TRANSCRIPT, 'a') as f:
        f.write(line + chr(10))
    print(line, flush=True)


def run(args, timeout=90, check=True, quiet=False):
    """Run a command in its own process group; kill the group on timeout so nothing can hang."""
    t0 = time.time()
    if not quiet:
        print('+ ' + ' '.join(args), flush=True)
    p = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                         errors='replace', start_new_session=True)
    timed_out = False
    try:
        out, err = p.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        timed_out = True
        try:
            os.killpg(os.getpgid(p.pid), signal.SIGKILL)
        except Exception:
            p.kill()
        try:
            out, err = p.communicate(timeout=10)
        except Exception:
            out, err = '', ''
    dt = time.time() - t0
    r = Result(-9 if timed_out else p.returncode, out or '', err or '', timed_out, dt)
    status = 'exit=%s%s %.1fs' % (r.returncode, ' TIMEOUT' if timed_out else '', dt)
    tail = (r.stdout or '').strip()
    err_tail = (r.stderr or '').strip()
    with open(TRANSCRIPT, 'a') as f:
        f.write('$ %s -> %s%s' % (' '.join(args), status, chr(10)))
        if tail:
            f.write(tail[-3000:] + chr(10))
        if err_tail:
            f.write('stderr: ' + err_tail[-1500:] + chr(10))
    if not quiet:
        print('  -> ' + status, flush=True)
    if check and (timed_out or r.returncode != 0):
        tail = (err_tail or tail or '')[-600:]
        raise RuntimeError('command failed (%s): %s %s' % (status, ' '.join(args), tail))
    return r


def device_state(udid):
    st = run(['xcrun', 'simctl', 'list', 'devices', '-j'], 45, check=False, quiet=True)
    try:
        for devices in json.loads(st.stdout).get('devices', {}).values():
            for dev in devices:
                if dev.get('udid') == udid:
                    return dev.get('state', 'unknown')
    except Exception:
        pass
    return 'unknown'


def smoke():
    if os.path.exists(TRANSCRIPT):
        os.remove(TRANSCRIPT)
    note('start (UTC); CI run ' + os.environ.get('GITHUB_RUN_ID', 'local'))
    listing = run(['xcrun', 'simctl', 'list', 'devices', 'available', '--json'], 45)
    devices = json.loads(listing.stdout).get('devices', {})
    picked = None
    for runtime in sorted(devices.keys(), reverse=True):
        if 'iOS' not in runtime:
            continue
        for dev in devices[runtime]:
            if dev.get('isAvailable') and dev.get('name', '').startswith('iPhone'):
                picked = (runtime, dev)
                break
        if picked:
            break
    if not picked:
        note('No available iPhone simulator found')
        note(listing.stdout[:4000])
        return 1
    runtime, dev = picked
    udid = dev['udid']
    dev_name = dev['name']
    note('existing device: %s %s %s (state %s)' % (dev_name, udid, runtime, dev.get('state')))

    # Prefer a fresh device created just for this run (a clean state avoids broken pre-created devices);
    # fall back to the existing device if creation is not possible.
    created_fresh = False
    dev_type = dev.get('deviceTypeIdentifier')
    if dev_type:
        cr = run(['xcrun', 'simctl', 'create', 'emberline-smoke', dev_type, runtime], 45, check=False)
        cand = cr.stdout.strip().splitlines()[-1].strip() if cr.stdout.strip() else ''
        if cr.returncode == 0 and len(cand) >= 20 and ' ' not in cand:
            udid = cand
            dev_name = 'fresh ' + dev_name
            created_fresh = True
            note('created fresh device: ' + udid)

    note('runtimes:')
    run(['xcrun', 'simctl', 'list', 'runtimes'], 45, check=False, quiet=True)

    state = device_state(udid)
    if state != 'Booted':
        run(['xcrun', 'simctl', 'boot', udid], 90, check=False)
        run(['xcrun', 'simctl', 'bootstatus', udid, '-b'], 240, check=False)
        state = device_state(udid)
        note('state after bootstatus: ' + state)
        if state != 'Booted':
            time.sleep(30)
            state = device_state(udid)
            note('state after extra wait: ' + state)
        if state != 'Booted':
            run(['xcrun', 'simctl', 'list', 'devices'], 30, check=False, quiet=True)
            note('SIMULATOR SMOKE TEST FAILED: simulator never booted')
            return 1

    apps = glob.glob(APP_GLOB)
    if not apps:
        note('SIMULATOR SMOKE TEST FAILED: Emberline.app for the simulator was not built')
        return 1
    inst = run(['xcrun', 'simctl', 'install', udid, apps[0]], 90, check=False)
    if inst.timed_out or inst.returncode != 0:
        note('SIMULATOR SMOKE TEST FAILED: install failed')
        return 1
    launch = run(['xcrun', 'simctl', 'launch', udid, BUNDLE_ID, '-EmberlineSmokeTest', '1'], 90, check=False)
    note('launch: ' + (launch.stdout.strip() or launch.stderr.strip() or 'no output'))

    shots = []
    for n, delay in enumerate(SHOT_DELAYS):
        time.sleep(delay)
        shot = 'simulator-%02d.png' % (n + 1)
        res = run(['xcrun', 'simctl', 'io', udid, 'screenshot', shot], 45, check=False)
        if res.returncode == 0 and os.path.exists(shot) and os.path.getsize(shot) > 0:
            shots.append(shot)
            note('screenshot: ' + shot)

    ps = run(['xcrun', 'simctl', 'spawn', udid, 'launchctl', 'list'], 45, check=False)
    plines = [l for l in ps.stdout.splitlines() if 'Emberline' in l or 'portcaligo' in l]
    if not plines:
        ps2 = run(['xcrun', 'simctl', 'spawn', udid, 'ps', '-ax'], 45, check=False)
        plines = [l for l in (ps2.stdout or '').splitlines() if 'Emberline' in l]

    pred = 'process == ' + Q + 'Emberline' + Q + ' OR eventMessage CONTAINS ' + Q + '[EMBERLINE]' + Q
    logres = run(['xcrun', 'simctl', 'spawn', udid, 'log', 'show', '--last', '6m', '--style', 'compact', '--predicate', pred], 120, check=False)
    logtext = logres.stdout or ''
    markers = [l for l in logtext.splitlines() if 'EMBERLINE' in l]
    if not markers:
        # Fallback: plain process predicate and a shorter window (still captures NSLog output).
        fb = run(['xcrun', 'simctl', 'spawn', udid, 'log', 'show', '--last', '3m', '--style', 'compact', '--predicate', 'process == ' + Q + 'Emberline' + Q], 120, check=False)
        logtext += chr(10) + '--- fallback log query (process == Emberline, last 3m) ---' + chr(10) + (fb.stdout or '')
        markers = [l for l in logtext.splitlines() if 'EMBERLINE' in l]
    with open('simulator-log.txt', 'w') as f:
        f.write(logtext)
        if logres.stderr:
            f.write(chr(10) + 'stderr:' + chr(10) + logres.stderr)

    smoke_lines = [l for l in markers if 'smoke' in l]
    ready_true = any(Q + 'ready' + Q + ':true' in l for l in smoke_lines)
    ember_true = any(Q + 'ember' + Q + ':true' in l for l in smoke_lines)
    process_ok = bool(plines)
    summary = [
        'simulator: %s (%s) %s%s' % (dev_name, udid, runtime, ' (fresh device)' if created_fresh else ''),
        'launch: ' + (launch.stdout.strip() or 'no output'),
        'process: ' + (' | '.join(plines) if plines else 'NOT FOUND'),
        'screenshots: ' + ', '.join(shots),
        'page booted (ember true in smoke log): ' + str(ember_true),
        'game ready (ready true in smoke log): ' + str(ready_true),
        'log markers (%d):' % len(markers),
    ] + markers[-80:]
    with open('simulator-smoke-summary.txt', 'w') as f:
        f.write(chr(10).join(summary) + chr(10))
    print(chr(10).join(summary[-30:]), flush=True)
    run(['xcrun', 'simctl', 'shutdown', udid], 30, check=False, quiet=True)
    if created_fresh:
        run(['xcrun', 'simctl', 'delete', udid], 30, check=False, quiet=True)
    if not (process_ok and ember_true and ready_true):
        note('SIMULATOR SMOKE TEST FAILED (process=%s, ember=%s, ready=%s)' % (process_ok, ember_true, ready_true))
        return 1
    note('SIMULATOR SMOKE TEST PASSED')
    return 0


def main():
    try:
        return smoke()
    except Exception as exc:  # keep the transcript and fail cleanly
        import traceback
        traceback.print_exc()
        try:
            note('EXCEPTION: ' + repr(exc))
        except Exception:
            pass
        return 1


if __name__ == '__main__':
    sys.exit(main())
