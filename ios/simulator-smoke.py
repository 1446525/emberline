#!/usr/bin/env python3
"""Boot an iPhone simulator on a macOS runner, install and launch Emberline, and record evidence.

Run from the ios/ directory after building for the simulator (xcodebuild -sdk iphonesimulator):
    python3 simulator-smoke.py

The app is launched with `-EmberlineSmokeTest 1`. In that mode GameViewController logs whether the web
bundle booted, starts a new game through window.__EMBER__ and logs readiness every two seconds. This
script captures screenshots, the process check, the app log and a summary, and exits non-zero unless the
app process stays up and the game reports ready:true. Evidence files are written to the current directory.
"""
import glob
import json
import os
import subprocess
import sys
import time

BUNDLE_ID = 'com.portcaligo.emberline'
APP_GLOB = 'build-sim/Build/Products/Debug-iphonesimulator/Emberline.app'
SHOT_DELAYS = [10, 12, 15, 20, 20, 15]  # seconds after launch; about 92 s of runtime in the simulator
Q = chr(34)


def run(args, check=True, timeout=420):
    print('+ ' + ' '.join(args), flush=True)
    return subprocess.run(args, check=check, capture_output=True, text=True, timeout=timeout)


def main():
    listing = run(['xcrun', 'simctl', 'list', 'devices', 'available', '--json'])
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
        print('No available iPhone simulator found')
        print(listing.stdout[:4000])
        return 1
    runtime, dev = picked
    udid = dev['udid']
    print('simulator: %s %s %s' % (dev['name'], udid, runtime), flush=True)
    run(['xcrun', 'simctl', 'boot', udid], check=False)
    run(['xcrun', 'simctl', 'bootstatus', udid, '-b'], timeout=900)
    apps = glob.glob(APP_GLOB)
    if not apps:
        print('Emberline.app for the simulator was not built')
        return 1
    run(['xcrun', 'simctl', 'install', udid, apps[0]])
    launch = run(['xcrun', 'simctl', 'launch', udid, BUNDLE_ID, '-EmberlineSmokeTest', '1'])
    print('launch: ' + launch.stdout.strip(), flush=True)
    shots = []
    for n, delay in enumerate(SHOT_DELAYS):
        time.sleep(delay)
        shot = 'simulator-%02d.png' % (n + 1)
        res = run(['xcrun', 'simctl', 'io', udid, 'screenshot', shot], check=False)
        if res.returncode == 0 and os.path.exists(shot):
            shots.append(shot)
            print('screenshot: ' + shot, flush=True)
    ps = run(['xcrun', 'simctl', 'spawn', udid, 'launchctl', 'list'], check=False)
    plines = [l for l in ps.stdout.splitlines() if 'Emberline' in l or 'portcaligo' in l]
    pred = 'process == ' + Q + 'Emberline' + Q + ' OR eventMessage CONTAINS ' + Q + '[EMBERLINE]' + Q
    logres = run(['xcrun', 'simctl', 'spawn', udid, 'log', 'show', '--last', '6m', '--style', 'compact', '--predicate', pred], check=False)
    logtext = logres.stdout or ''
    with open('simulator-log.txt', 'w') as f:
        f.write(logtext)
        if logres.stderr:
            f.write(chr(10) + 'stderr:' + chr(10) + logres.stderr)
    markers = [l for l in logtext.splitlines() if '[EMBERLINE]' in l]
    smoke = [l for l in markers if 'smoke' in l]
    ready_true = any(Q + 'ready' + Q + ':true' in l for l in smoke)
    ember_true = any(Q + 'ember' + Q + ':true' in l for l in smoke)
    process_ok = bool(plines)
    summary = [
        'simulator: %s (%s) %s' % (dev['name'], udid, runtime),
        'launch: ' + launch.stdout.strip(),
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
        print('SIMULATOR SMOKE TEST FAILED', flush=True)
        return 1
    print('SIMULATOR SMOKE TEST PASSED', flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
