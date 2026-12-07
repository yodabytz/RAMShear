#!/usr/bin/env python3
"""Build a native app bundle. No package dependencies or network access required."""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent
os.environ.setdefault('CLANG_MODULE_CACHE_PATH', str(ROOT / '.build' / 'module-cache'))
os.environ.setdefault('SWIFTPM_MODULECACHE_OVERRIDE', str(ROOT / '.build' / 'module-cache'))
APP_ID = 'com.ramshear.app'
HELPER_ID = 'com.ramshear.helper'

def run(*args):
    command = [str(arg) for arg in args]
    if command[:2] == ['xcrun', 'swiftc']:
        command += ['-module-cache-path', str(ROOT / '.build/module-cache')]
    subprocess.run(command, cwd=ROOT, check=True)

def plist(path, values):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(plistlib.dumps(values))

def write_icns(iconset, destination):
    # Standard PNG-backed ICNS chunks, including Retina representations.
    variants = [('icp4', 16, 1), ('ic11', 16, 2), ('icp5', 32, 1), ('ic12', 32, 2),
                ('ic07', 128, 1), ('ic13', 128, 2), ('ic08', 256, 1), ('ic14', 256, 2),
                ('ic09', 512, 1), ('ic10', 512, 2)]
    chunks = []
    for tag, size, scale in variants:
        suffix = '@2x' if scale == 2 else ''
        data = (iconset / f'icon_{size}x{size}{suffix}.png').read_bytes()
        chunks.append(tag.encode('ascii') + struct.pack('>I', len(data) + 8) + data)
    payload = b''.join(chunks)
    destination.write_bytes(b'icns' + struct.pack('>I', len(payload) + 8) + payload)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--universal', action='store_true', help='Build for Intel and Apple Silicon')
    parser.add_argument('--disable-swiftpm-sandbox', action='store_true', help='For environments that cannot nest the SwiftPM build sandbox')
    parser.add_argument('--identity', help='Developer ID Application signing identity')
    parser.add_argument('--team-id', help='Ten-character Apple Developer team ID')
    args = parser.parse_args()
    if bool(args.identity) != bool(args.team_id):
        parser.error('--identity and --team-id must be supplied together')
    if args.team_id and not re.fullmatch(r'[A-Z0-9]{10}', args.team_id):
        parser.error('Invalid team ID')
    build = ROOT / 'build'
    build.mkdir(exist_ok=True)
    architectures = ['arm64', 'x86_64'] if args.universal else [os.uname().machine]
    swift_args = ['swift', 'build', '-c', 'release', '--product', 'RAMShear',
                  '--cache-path', str(ROOT / '.build/cache'),
                  '--config-path', str(ROOT / '.build/config'),
                  '--security-path', str(ROOT / '.build/security')]
    if args.disable_swiftpm_sandbox:
        swift_args.append('--disable-sandbox')
    for arch in architectures:
        swift_args += ['--arch', arch]
    run(*swift_args)
    bin_path = Path(subprocess.check_output(swift_args + ['--show-bin-path'], cwd=ROOT, text=True).strip())
    # Assemble out of Finder's view, so it never sees a visible app bundle
    # with an unfinished Info.plist or a missing icon during packaging.
    staging = tempfile.TemporaryDirectory(prefix='.RAMShear-', dir=build)
    app = Path(staging.name) / 'RAMShear.app'
    final_app = build / 'RAMShear.app'
    contents = app / 'Contents'
    macos = contents / 'MacOS'
    macos.mkdir(parents=True)
    shutil.copy2(bin_path / 'RAMShear', macos / 'RAMShear')
    info = {
        'CFBundleIdentifier': APP_ID, 'CFBundleName': 'RAMShear',
        'CFBundleDisplayName': 'RAMShear', 'CFBundleExecutable': 'RAMShear',
        'CFBundlePackageType': 'APPL', 'CFBundleShortVersionString': '2.7.0',
        'CFBundleVersion': '16', 'LSMinimumSystemVersion': '12.0', 'LSUIElement': True,
        'NSHighResolutionCapable': True,
        'NSHumanReadableCopyright': 'RAMShear',
    }
    if args.team_id:
        info['RAMShearTeamID'] = args.team_id
    # Both parties pin the same Developer ID team and their precise identifiers.
    # Ad-hoc builds compile/package the helper but cannot install it as root.
    team = args.team_id or 'UNSIGNED'
    def requirement(identifier):
        return f'anchor apple generic and identifier "{identifier}" and certificate leaf[subject.OU] = "{team}"'
    info['SMPrivilegedExecutables'] = {HELPER_ID: requirement(HELPER_ID)}
    info['RAMShearReleaseSigned'] = bool(args.identity)
    helper_inputs = build / 'helper-support'
    plist(helper_inputs / 'Info.plist', {
        'CFBundleIdentifier': HELPER_ID, 'CFBundleName': 'RAMShearHelper',
        'CFBundleVersion': '16', 'CFBundleShortVersionString': '2.7.0',
        'SMAuthorizedClients': [requirement(APP_ID)],
        'RAMShearReleaseSigned': bool(args.identity),
    })
    plist(helper_inputs / 'launchd.plist', {
        'Label': HELPER_ID, 'MachServices': {HELPER_ID: True},
        'ProcessType': 'Background', 'RunAtLoad': False,
    })
    helper_args = swift_args.copy()
    helper_args[helper_args.index('--product') + 1] = 'RAMShearHelper'
    for section, path in [('__info_plist', helper_inputs / 'Info.plist'),
                          ('__launchd_plist', helper_inputs / 'launchd.plist')]:
        for flag in ['-sectcreate', '__TEXT', section, str(path)]:
            helper_args += ['-Xlinker', flag]
    run(*helper_args)
    helper = contents / 'Library/LaunchServices' / HELPER_ID
    helper.parent.mkdir(parents=True)
    shutil.copy2(bin_path / 'RAMShearHelper', helper)
    plist(contents / 'Info.plist', info)
    login = contents / 'Library' / 'LoginItems' / 'RAMShearLogin.app' / 'Contents'
    (login / 'MacOS').mkdir(parents=True)
    plist(login / 'Info.plist', {
        'CFBundleIdentifier': 'com.ramshear.login', 'CFBundleName': 'RAMShearLogin',
        'CFBundleExecutable': 'RAMShearLogin', 'CFBundlePackageType': 'APPL',
        'CFBundleVersion': '1', 'LSUIElement': True, 'LSMinimumSystemVersion': '12.0'
    })
    with tempfile.TemporaryDirectory(prefix='ramshear-') as temp:
        temp = Path(temp)
        icon_source = temp / 'IconMain.swift'
        icon_source.write_text((ROOT / 'Support/MakeIcon.swift').read_text())
        run('xcrun', 'swiftc', '-O', icon_source, '-o', temp / 'make-icon')
        run(temp / 'make-icon', ROOT / 'Sources/RAMShear/Resources/app-icon.png', temp / 'RAMShear.iconset')
        (contents / 'Resources').mkdir()
        for filename in ['app-icon.png', 'statusbar-icon.png']:
            shutil.copy2(ROOT / 'Sources/RAMShear/Resources' / filename, contents / 'Resources' / filename)
        icon_file = temp / 'RAMShear.icns'
        write_icns(temp / 'RAMShear.iconset', icon_file)
        # Give changed artwork a new resource identity instead of reusing a
        # filename Finder may have cached for an earlier development build.
        digest = hashlib.sha256(icon_file.read_bytes()).hexdigest()[:12]
        icon_name = f'RAMShear-{digest}.icns'
        shutil.copy2(icon_file, contents / 'Resources' / icon_name)
        info['CFBundleIconFile'] = icon_name
        plist(contents / 'Info.plist', info)
        login_bins = []
        for arch in architectures:
            login_bin = temp / f'login-{arch}'
            run('xcrun', 'swiftc', '-O', '-target', f'{arch}-apple-macosx12.0', ROOT / 'Support/LoginMain.swift', '-o', login_bin)
            login_bins.append(login_bin)
        run('xcrun', 'lipo', '-create', *login_bins, '-output', login / 'MacOS' / 'RAMShearLogin')
    identity = args.identity or '-'
    options = ['--options', 'runtime'] + (['--timestamp'] if args.identity else [])
    for target in [helper, login.parent, app]:
        run('codesign', '--force', '--sign', identity, *options, target)
    run('codesign', '--verify', '--deep', '--strict', app)
    previous_app = Path(staging.name) / 'previous.app'
    if final_app.exists():
        final_app.rename(previous_app)
    try:
        app.rename(final_app)
    except OSError:
        if previous_app.exists():
            previous_app.rename(final_app)
        raise
    os.utime(final_app, None)
    staging.cleanup()
    print(f'\nBuilt {final_app}')
    if not args.identity:
        print('Ad-hoc development build: embedded root helper requires Developer ID signing before authorization. Native cleaning remains available.')

if __name__ == '__main__':
    main()
