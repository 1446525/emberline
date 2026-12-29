#!/usr/bin/env python3
"""Boot an iPhone simulator on a macOS runner, install and launch Emberline, and record evidence.

Run from the ios/ directory after building for the simulator (xcodebuild -sdk iphonesimulator):
    python3 simulator-smoke.py

The app is launched with `-EmberlineSmokeTest 1`. In that mode GameViewController logs whether the web
bundle booted, starts a new game through window.__EMBER__ and logs readiness every two seconds. This
script captures screenshots, the process check, the app log and a summary, and exits non-zero unless the
app process stays up and the game reports ready:true. Evidence files are written to the current directory.

Every command runs in its own process group with a hard timeout (the whole group is killed on timeout), so
a stuck `xcrun simctl` command can never block the CI job. A transcript with timings is written to
simulator-commands.txt after each command.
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


def note(text):
    with open(TRANSCRIPT, 'a') as f:
        f.write(text + chr(10))
    print(text, flush=True)


def run(args, timeout=120, check=True, quiet=False):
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
            out, err = p.communicate(timeout=15)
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
    st = run(['xcrun', 'simctl', 'list', 'devices', '-j'], 60, check=False, quiet=True)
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
    listing = run(['xcrun', 'simctl', 'list', 'devices', 'available', '--json'], 60)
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
    note('simulator: %s %s %s (state %s)' % (dev['name'], udid, runtime, dev.get('state')))

    # Boot. bootstatus can be slow on a fresh runner, so it has its own timeout and we confirm the
    # state with `simctl list` afterwards instead of trusting a single command.
    run(['xcrun', 'simctl', 'list', 'runtimes'], 60, check=False, quiet=True)
    if dev.get('state') != 'Booted':
        run(['xcrun', 'simctl', 'boot', udid], 180, check=False)
        # Opening Simulator.app helps CoreSimulator finish booting on some virtualized runners; ignore failures.
        run(['open', '-a', 'Simulator', '--args', '-CurrentDeviceUDID', udid], 30, check=False)
        run(['xcrun', 'simctl', 'bootstatus', udid, '-b'], 600, check=False)
        state = device_state(udid)
        note('state after bootstatus: ' + state)
        if state != 'Booted':
            note('Simulator did not reach the Booted state; giving CoreSimulator one more minute')
            time.sleep(45)
            state = device_state(udid)
            note('state after extra wait: ' + state)
            if state != 'Booted':
                note('SIMULATOR SMOKE TEST FAILED: simulator never booted')
                return 1

    apps = glob.glob(APP_GLOB)
    if not apps:
        note('Emberline.app for the simulator was not built')
        return 1
    inst = run(['xcrun', 'simctl', 'install', udid, apps[0]], 180, check=False)
    if inst.timed_out or inst.returncode != 0:
        note('SIMULATOR SMOKE TEST FAILED: install failed')
        return 1
    launch = run(['xcrun', 'simctl', 'launch', udid, BUNDLE_ID, '-EmberlineSmokeTest', '1'], 180, check=False)
    note('launch: ' + (launch.stdout.strip() or launch.stderr.strip() or 'no output'))

    shots = []
    for n, delay in enumerate(SHOT_DELAYS):
        time.sleep(delay)
        shot = 'simulator-%02d.png' % (n + 1)
        res = run(['xcrun', 'simctl', 'io', udid, 'screenshot', shot], 60, check=False)
        if res.returncode == 0 and os.path.exists(shot) and os.path.getsize(shot) > 0:
            shots.append(shot)
            note('screenshot: ' + shot)

    ps = run(['xcrun', 'simctl', 'spawn', udid, 'launchctl', 'list'], 60, check=False)
    plines = [l for l in ps.stdout.splitlines() if 'Emberline' in l or 'portcaligo' in l]
    if not plines:
        ps2 = run(['xcrun', 'simctl', 'spawn', udid, 'ps', '-ax'], 60, check=False)
        plines = [l for l in (ps2.stdout or '').splitlines() if 'Emberline' in l]

    pred = 'process == ' + Q + 'Emberline' + Q + ' OR eventMessage CONTAINS ' + Q + '[EMBERLINE]' + Q
    logres = run(['xcrun', 'simctl', 'spawn', udid, 'log', 'show', '--last', '6m', '--style', 'compact', '--predicate', pred], 150, check=False)
    logtext = logres.stdout or ''
    if '[EMBERLINE]' not in logtext:
        # Fallback: plain process predicate and a shorter window (still captures NSLog output).
        fb = run(['xcrun', 'simctl', 'spawn', udid, 'log', 'show', '--last', '3m', '--style', 'compact', '--predicate', 'process == ' + Q + 'Emberline' + Q], 150, check=False)
        logtext += chr(10) + '--- fallback log query (process == Emberline, last 3m) ---' + chr(10) + (fb.stdout or '')
    with open('simulator-log.txt', 'w') as f:
        f.write(logtext)
        if logres.stderr:
            f.write(chr(10) + 'stderr:' + chr(10) + logres.stderr)

    markers = [l for l in logtext.splitlines() if 'EMBERLINE' in l]
    smoke_lines = [l for l in markers if 'smoke' in l]
    ready_true = any(Q + 'ready' + Q + ':true' in l for l in smoke_lines)
    ember_true = any(Q + 'ember' + Q + ':true' in l for l in smoke_lines)
    process_ok = bool(plines)
    summary = [
        'simulator: %s (%s) %s' % (dev['name'], udid, runtime),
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
