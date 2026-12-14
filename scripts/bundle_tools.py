import hashlib
import pathlib, subprocess, shutil, tempfile, re, os, urllib.request

root = pathlib.Path(__file__).resolve().parent.parent
resources = root / 'dist/Otherform.app/Contents/Resources'
names = ('ffmpeg', 'ffprobe', 'cwebp', 'dwebp')
bin_dir = pathlib.Path('/opt/homebrew/bin')
missing = [name for name in names if not (bin_dir / name).is_file()]
if missing:
    raise SystemExit('Missing ' + ', '.join(missing) + '. Run brew install ffmpeg webp before building.')
stage = tempfile.TemporaryDirectory(dir=resources)
tools = pathlib.Path(stage.name) / 'tools'
libs = tools / 'lib'
libs.mkdir(parents=True, exist_ok=True)
seen = {}
originals = {}

def deps(p):
    lines = subprocess.check_output(['/usr/bin/otool', '-L', str(p)], text=True).splitlines()[1:]
    return [line.strip().split(' (')[0] for line in lines if line.strip().startswith(('/opt/homebrew/', '@rpath/', '@loader_path/'))]

def resolved(path, parent):
    if path.startswith('@rpath/'):
        candidate = pathlib.Path(parent).resolve().parent.parent / 'lib' / path.split('/', 1)[1]
        if candidate.exists():
            return candidate.resolve()
        return (pathlib.Path('/opt/homebrew/lib') / path.split('/', 1)[1]).resolve()
    if path.startswith('@loader_path/'):
        return (pathlib.Path(parent).resolve().parent / path.split('/', 1)[1]).resolve()
    return pathlib.Path(path).resolve()

def copylib(path):
    source = pathlib.Path(path).resolve()
    name = source.name
    if name in seen:
        if seen[name] != str(source):
            raise RuntimeError('Library name collision ' + name)
        return
    seen[name] = str(source)
    dest = libs / name
    shutil.copy2(source, dest)
    dest.chmod(0o755)
    originals[str(dest)] = str(source)
    children = deps(source)
    for child in children:
        copylib(resolved(child, source))
    subprocess.run(['/usr/bin/install_name_tool', '-id', '@loader_path/' + name, str(dest)], check=True)
    for child in children:
        subprocess.run(['/usr/bin/install_name_tool', '-change', child, '@loader_path/' + resolved(child, source).name, str(dest)], check=True)

for name in names:
    source = bin_dir / name
    dest = tools / name
    shutil.copy2(source, dest)
    dest.chmod(0o755)
    originals[str(dest)] = str(source.resolve())
    for child in deps(source):
        copylib(resolved(child, source))
        subprocess.run(['/usr/bin/install_name_tool', '-change', child, '@loader_path/lib/' + resolved(child, source).name, str(dest)], check=True)

# Bundle standalone yt-dlp_macos binary (zero Python dependency, self-contained Mach-O).
ytdlp_src = os.environ.get('OTHERFORM_YTDLP_BIN')
ytdlp_cache = root / 'build/cache/yt-dlp_macos'

def fetch_ytdlp(cache):
    base = 'https://github.com/yt-dlp/yt-dlp/releases/latest/download/'
    temporary = None
    try:
        cache.parent.mkdir(parents=True, exist_ok=True)
        with urllib.request.urlopen(base + 'SHA2-256SUMS', timeout=30) as response:
            sums = response.read().decode('utf-8')
        match = re.search(r'^([a-fA-F0-9]{64})[ \t]+\*?yt-dlp_macos\r?$', sums, re.M)
        if not match:
            raise SystemExit('Missing SHA-256 for yt-dlp_macos')
        digest = hashlib.sha256()
        with tempfile.NamedTemporaryFile(dir=cache.parent, delete=False) as output:
            temporary = pathlib.Path(output.name)
            with urllib.request.urlopen(base + 'yt-dlp_macos', timeout=90) as response:
                while chunk := response.read(1024 * 1024):
                    digest.update(chunk)
                    output.write(chunk)
        if not temporary.stat().st_size or digest.hexdigest() != match[1].lower():
            raise SystemExit('SHA-256 verification failed for yt-dlp_macos')
        temporary.chmod(0o755)
        temporary.replace(cache)
    except Exception as exc:
        raise SystemExit(f'Could not fetch yt-dlp_macos: {exc}') from exc
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)

ytdlp_path = pathlib.Path(ytdlp_src) if ytdlp_src else ytdlp_cache
if not ytdlp_src and not ytdlp_cache.exists():
    fetch_ytdlp(ytdlp_cache)
if not ytdlp_path.is_file() or not ytdlp_path.stat().st_size or not os.access(ytdlp_path, os.X_OK):
    raise SystemExit('Missing, empty or non-executable yt-dlp_macos: ' + str(ytdlp_path))
ytdlp_dest = tools / 'yt-dlp'
shutil.copy2(ytdlp_path, ytdlp_dest)
ytdlp_dest.chmod(0o755)

def private_rpaths(dest):
    commands = subprocess.check_output(['/usr/bin/otool', '-arch', 'all', '-l', dest], text=True)
    paths = re.findall(r'cmd LC_RPATH\s+cmdsize \d+\s+path (.*?) \(offset \d+\)', commands)
    return sorted({path for path in paths if path.startswith(('/opt/homebrew/', '/usr/local/', '/Users/'))})

def version_tuple(value):
    if not re.fullmatch(r'\d+(?:\.\d+){0,2}', value):
        raise SystemExit('Invalid macOS version: ' + value)
    parts = tuple(map(int, value.split('.')))
    return parts + (0,) * (3 - len(parts))

def minimum_os(dest):
    builds = subprocess.check_output(['/usr/bin/vtool', '-show-build', dest], text=True)
    versions = re.findall(r'^\s*minos ([\d.]+)', builds, re.M)
    versions += re.findall(r'cmd LC_VERSION_MIN_MACOSX\s+cmdsize \d+\s+version ([\d.]+)', builds)
    if not versions:
        raise SystemExit('Missing macOS deployment target: ' + dest)
    return max(versions, key=version_tuple)

binaries = [*originals, str(ytdlp_dest)]
for dest in binaries:
    for path in private_rpaths(dest):
        subprocess.run(['/usr/bin/install_name_tool', '-delete_rpath', path, dest], check=True)
    subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', dest], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

targets = {}
for dest in binaries:
    if private_rpaths(dest):
        raise SystemExit('Non-portable LC_RPATH remains in ' + dest)
    targets[dest] = minimum_os(dest)

highest = max(targets, key=lambda dest: version_tuple(targets[dest]))
print('Maximum bundled minOS:', targets[highest], pathlib.Path(highest).name)
limit = os.environ.get('OTHERFORM_MAX_MIN_OS')
if limit is not None and version_tuple(targets[highest]) > version_tuple(limit):
    raise SystemExit(f'{highest} requires macOS {targets[highest]}, exceeding {limit}')

for dest in originals:
    for line in subprocess.check_output(['/usr/bin/otool', '-L', dest], text=True).splitlines()[1:]:
        ref = line.strip().split(' (')[0]
        if ref.startswith(('/usr/lib/', '/System/Library/')):
            continue
        if not ref.startswith('@loader_path/') or not (pathlib.Path(dest).parent / ref[13:]).is_file():
            raise RuntimeError('Non-portable dependency: ' + ref)

for name in names:
    subprocess.run([str(tools / name), '-version'], check=True, timeout=15,
                   env={'PATH': '/usr/bin:/bin'}, stdout=subprocess.DEVNULL)

ytdlp_ver = subprocess.check_output(
    [str(ytdlp_dest), '--version'], timeout=20,
    env={'PATH': '/usr/bin:/bin'}, text=True
).strip()
ytdlp_notice = pathlib.Path(stage.name) / 'Licenses/yt-dlp'
ytdlp_notice.mkdir(parents=True, exist_ok=True)
(ytdlp_notice / 'Source.txt').write_text(
    f'yt-dlp {ytdlp_ver}\nhttps://github.com/yt-dlp/yt-dlp\nhttps://github.com/yt-dlp/yt-dlp/releases/tag/{ytdlp_ver}\nStandalone binary: GPLv3 or later\n'
)
if not re.fullmatch(r'[0-9]+(?:[.][0-9]+)+', ytdlp_ver):
    raise SystemExit('Unexpected yt-dlp version')
for filename in ('LICENSE', 'THIRD_PARTY_LICENSES.txt'):
    url = f'https://raw.githubusercontent.com/yt-dlp/yt-dlp/{ytdlp_ver}/{filename}'
    with urllib.request.urlopen(url, timeout=30) as response:
        (ytdlp_notice / filename).write_bytes(response.read())
print('Bundled standalone yt-dlp', ytdlp_ver)

notices = pathlib.Path(stage.name) / 'Licenses'
notices.mkdir(exist_ok=True)
processed = set()
for source in sorted(set(originals.values())):
    p = pathlib.Path(source)
    if '/Cellar/' in source:
        base = pathlib.Path('/opt/homebrew/Cellar') / p.parts[4] / p.parts[5]
        if base in processed:
            continue
        processed.add(base)
        folder = notices / base.parent.name
        folder.mkdir(exist_ok=True)
        recipe = next((base / '.brew').glob('*.rb')).read_text()
        url = re.search(r'^\s*url "([^"]+)"', recipe, re.M)
        digest = re.search(r'^\s*(?:sha256|revision:)\s+"([0-9a-f]{40,64})"', recipe, re.M)
        if not url:
            raise RuntimeError('Missing source URL for ' + folder.name)
        info = [folder.name + ' ' + base.name, url[1]]
        if digest:
            info.append(digest[0].strip())
        (folder / 'Source.txt').write_text('\n'.join(info) + '\n')
        (folder / 'Formula.rb').write_text(recipe)
        for f in base.rglob('*'):
            if f.is_file() and f.name.upper().startswith(('LICENSE', 'COPYING', 'NOTICE', 'AUTHORS')):
                shutil.copy2(f, folder / f.name)

for folder in (tools, notices):
    target = resources / folder.name
    if target.exists():
        target.rename(pathlib.Path(stage.name) / ('old-' + folder.name))
    folder.rename(target)
stage.cleanup()
print('Bundled', len(originals), 'executables/libraries')
