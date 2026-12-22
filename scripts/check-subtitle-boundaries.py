#!/usr/bin/env python3
"""Guard module ownership; catches dependency creep rather than coding style."""
from pathlib import Path
import re
root = Path(__file__).resolve().parents[1]
source = root / 'Sources/BDMenuPlayer'
failures = []
for path in source.rglob('*.swift'):
    text = path.read_text()
    imports = set(re.findall(r'^import (\w+)', text, re.M))
    if 'CASSBridge' in imports and path.name != 'SubtitleRenderer.swift':
        failures.append(f'{path.name}: renderer C API escaped its adapter')
    if 'CVLCBridge' in imports and path.name not in {'PlaybackController.swift', 'VLCPlaybackBackend.swift'}:
        failures.append(f'{path.name}: playback API escaped its adapter')
    if path.name in {'SubtitleLibrary.swift', 'SubtitleDocument.swift', 'SubtitleSession.swift'} and imports & {'AppKit', 'SwiftUI', 'CVLCBridge', 'CASSBridge'}:
        failures.append(f'{path.name}: data/session logic depends on UI or native engines')
    if path.name == 'PlaybackController.swift' and re.search(r'\b(SubtitleDocument|SubtitleSession|SubtitleAsset|ASSSubtitleRenderer|subtitleLines)\b', text):
        failures.append('PlaybackController.swift: subtitle processing returned to playback')
    if path.name == 'SubtitleLibrary.swift' and re.search(r'\b(PlaybackController|SubtitleRendering|SubtitleBitmap|CGImage)\b', text):
        failures.append('SubtitleLibrary.swift: renderer/playback objects entered storage')
for failure in failures:
    print(failure)
if failures:
    raise SystemExit(1)
print('Subtitle ownership boundaries: passed')
