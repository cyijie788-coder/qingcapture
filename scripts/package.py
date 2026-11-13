#!/usr/bin/env python3
"""Package the signed app with UTF-8 paths and executable permissions."""
import argparse
import hashlib
import plistlib
from pathlib import Path
import zipfile

root = Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser()
parser.add_argument('--app', type=Path, default=root / 'build' / '轻截.app')
args = parser.parse_args()
app = args.app.resolve()
info = plistlib.loads((app / 'Contents' / 'Info.plist').read_bytes())
version = info['CFBundleShortVersionString']
destination = root / 'downloads'
destination.mkdir(exist_ok=True)
archive = destination / f'QingCapture-v{version}-macOS-arm64.zip'
with zipfile.ZipFile(archive, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=9) as bundle:
    bundle.write(app, '轻截.app')
    for path in sorted(app.rglob('*')):
        bundle.write(path, str(Path('轻截.app') / path.relative_to(app)))
with zipfile.ZipFile(archive) as bundle:
    assert bundle.testzip() is None
    executable = bundle.getinfo('轻截.app/Contents/MacOS/QingCapture')
    assert (executable.external_attr >> 16) & 0o111
checksum = hashlib.sha256(archive.read_bytes()).hexdigest()
(destination / 'SHA256SUMS.txt').write_text(f'{checksum}  {archive.name}\n')
print(archive)
print(f'SHA256: {checksum}')
