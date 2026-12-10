"""Package rendered PNG iconset directories into standard macOS ICNS files."""
from pathlib import Path
import struct, sys

root = Path(__file__).resolve().parent.parent
entries = [
    ('icp4', '16x16'), ('icp5', '32x32'), ('icp6', '32x32@2x'),
    ('ic07', '128x128'), ('ic08', '256x256'), ('ic09', '512x512'),
    ('ic10', '512x512@2x'), ('ic11', '16x16@2x'), ('ic12', '32x32@2x'),
    ('ic13', '128x128@2x'), ('ic14', '256x256@2x')
]

def pack(iconset_dir: Path, out_icns: Path):
    body = b''
    for tag, name in entries:
        data = (iconset_dir / f'icon_{name}.png').read_bytes()
        body += tag.encode('ascii') + struct.pack('>I', len(data) + 8) + data
    out_icns.write_bytes(b'icns' + struct.pack('>I', len(body) + 8) + body)

if len(sys.argv) == 3:
    pack(Path(sys.argv[1]), Path(sys.argv[2]))
else:
    pack(root / 'work/Otherform.iconset', root / 'Assets/AppIcon.icns')
    dark_set = root / 'work/Otherform-Dark.iconset'
    if dark_set.exists():
        pack(dark_set, root / 'Assets/AppIcon-Dark.icns')
