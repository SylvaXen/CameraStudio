#!/usr/bin/env python3
"""用 LaunchServices 模拟 Finder 首次多选打开，隔离项目并只终止本脚本启动的进程。"""
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time

app = Path(sys.argv[1]).resolve()
with (app / 'Contents/Info.plist').open('rb') as file:
    info = plistlib.load(file)
assert info['CFBundleIconFile'], 'Missing application icon'
assert 'public.image' in info['CFBundleDocumentTypes'][0]['LSItemContentTypes']
executable = app / 'Contents/MacOS' / info['CFBundleExecutable']
def pids():
    result = subprocess.run(['pgrep', '-f', str(executable)], capture_output=True, text=True)
    return {int(value) for value in result.stdout.split()}

before = pids()
with tempfile.TemporaryDirectory(prefix='camerastudio-open-test-') as temporary:
    root = Path(temporary)
    source = Path(__file__).resolve().parents[1] / 'Apps/MacApp/Resources/Assets.xcassets/AppIcon.appiconset/icon-512.png'
    first, second = root / 'first.png', root / 'second.png'
    shutil.copyfile(source, first)
    shutil.copyfile(source, second)
    try:
        subprocess.run(['open', '-n', '-g', '-a', str(app), '--env', f'CAMERASTUDIO_TEST_PROJECT_ROOT={root / "Project"}', '--env', 'CAMERASTUDIO_TEST_LANGUAGE=en', '--stdout', str(root / 'stdout.log'), '--stderr', str(root / 'stderr.log'), str(first), str(second)], check=True)
        index = root / 'Project/Database/project.json'
        deadline = time.monotonic() + 25
        while time.monotonic() < deadline:
            if index.exists():
                manifest = json.loads(index.read_text())
                if len(manifest['assets']) == 2:
                    assert {a['originalName'] for a in manifest['assets']} == {'first.png', 'second.png'}
                    assert all((root / 'Project' / a['originalPath']).read_bytes() == source.read_bytes() for a in manifest['assets'])
                    menus_path = root / 'Project/menus.json'
                    if not menus_path.exists():
                        time.sleep(0.1)
                        continue
                    menus = json.loads(menus_path.read_text())
                    for title in ['Show Tool Panel', 'Show Rulers', 'Show Library Sidebar', 'Show Filmstrip', 'Open Local Photos…', 'Export Photo…', 'Language', 'Appearance', 'Device Manager', 'Crop on Canvas', 'Undo Photo Adjustment']:
                        assert any(item.endswith('/' + title) for item in menus), 'Missing View command: ' + title
                    for title in ['Close All Photos', 'Privacy Policy', 'User Guide']:
                        assert any(item.endswith('/' + title) for item in menus), 'Missing macOS command: ' + title
                    for title in ['Show Edit Panel', 'Show History', 'Rotate 90° Clockwise']:
                        assert not any(item.endswith('/' + title) for item in menus), 'Unexpected editing command: ' + title
                    print('PASS: app icon + file association + cold-launch multi-file open + original integrity + menu commands')
                    break
            time.sleep(0.1)
        else:
            print('Project initialized:', index.exists())
            if index.exists(): print('Imported count:', len(json.loads(index.read_text())['assets']))
            if (root / 'stderr.log').exists(): print((root / 'stderr.log').read_text()[-3000:])
            raise RuntimeError('Finder-style open did not import both files within 25 seconds')
    finally:
        for pid in pids() - before:
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
