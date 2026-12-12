import pathlib, subprocess, shutil, tempfile, re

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

for dest in originals:
    subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', dest], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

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
