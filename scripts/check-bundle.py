#!/usr/bin/env python3
"""Reject incomplete or OS-incompatible self-contained release bundles."""
from pathlib import Path
import plistlib, re, subprocess, sys
app = Path(sys.argv[1])
info = plistlib.loads((app/'Contents/Info.plist').read_bytes())
minimum = tuple(map(int, info['LSMinimumSystemVersion'].split('.')))
files = [app/'Contents/MacOS'/info['CFBundleExecutable']] + list((app/'Contents/Frameworks').glob('*.dylib'))
failures=[]
for file in files:
    deps = '\n'.join(subprocess.check_output(['otool','-L',str(file)],text=True).splitlines()[1:])
    if '/opt/homebrew/' in deps or '/Users/' in deps:
        failures.append(f'{file.name}: unbundled local dependency')
    for name in re.findall(r'@rpath/(\S+)', deps):
        if not any((app/'Contents'/folder/name).exists() for folder in ('Frameworks','Resources/VLC/lib')):
            failures.append(f'{file.name}: {name} is missing from the bundle')
    commands = subprocess.check_output(['otool','-l',str(file)],text=True)
    matches = re.findall(r'\b(?:minos|version)\s+(\d+\.\d+(?:\.\d+)?)', commands)
    # Only version declarations immediately following build/min-version load
    # commands represent deployment floors, not arbitrary dylib versions.
    matches = re.findall(r'cmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform \d+\s+minos (\S+)',commands) + re.findall(r'cmd LC_VERSION_MIN_MACOSX\s+cmdsize \d+\s+version (\S+)',commands)
    for match in matches:
        version=tuple(map(int,match.split('.')))
        if (version+(0,0,0))[:3] > (minimum+(0,0,0))[:3]:
            failures.append(f'{file.name}: requires macOS {match}, app advertises {info["LSMinimumSystemVersion"]}')
    rpaths=re.findall(r'cmd LC_RPATH\s+cmdsize \d+\s+path (\S+)',commands)
    if any('/Users/' in p or '/opt/homebrew/' in p for p in rpaths):
        failures.append(f'{file.name}: development runtime search path remains')
for failure in failures:
    print(failure)
if failures: raise SystemExit(1)
print(f'Bundle: {len(files)} binaries, dependencies and macOS minimum verified')
