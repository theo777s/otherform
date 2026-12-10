import pathlib, subprocess, shutil

root = pathlib.Path(__file__).resolve().parent.parent
resources = root / 'dist/Otherform.app/Contents/Resources'
tools = resources / 'tools'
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

for name in ['ffmpeg', 'ffprobe', 'cwebp', 'dwebp']:
    source = pathlib.Path('/opt/homebrew/bin') / name
    if not source.exists():
        continue
    dest = tools / name
    shutil.copy2(source, dest)
    dest.chmod(0o755)
    originals[str(dest)] = str(source.resolve())
    for child in deps(source):
        copylib(resolved(child, source))
        subprocess.run(['/usr/bin/install_name_tool', '-change', child, '@loader_path/lib/' + resolved(child, source).name, str(dest)], check=True)

for dest in originals:
    subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', dest], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

notices = resources / 'Licenses'
notices.mkdir(exist_ok=True)
for source in set(originals.values()):
    p = pathlib.Path(source)
    if '/Cellar/' in source:
        base = pathlib.Path('/opt/homebrew/Cellar') / p.parts[4] / p.parts[5]
        folder = notices / base.parent.name
        folder.mkdir(exist_ok=True)
        for f in base.rglob('*'):
            if f.is_file() and f.name.upper().startswith(('LICENSE', 'COPYING', 'NOTICE', 'AUTHORS')):
                shutil.copy2(f, folder / f.name)

print('Bundled', len(originals), 'executables/libraries')
