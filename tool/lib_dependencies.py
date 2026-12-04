import os
import shutil
import subprocess

'''
Converts `ldd` output into a list of .so paths to be bundled, and copy the files into AppDir.
Loosely adapted from https://github.com/fastforgedev/fastforge/blob/main/crates/app_packager/src/linux/appimage.rs
'''

SKIP_LIBS = ['libapp.so', 'libflutter_linux_gtk.so', 'libgtk-3.so.0']

def process_file(path):
    raw_names = subprocess.run(['ldd', '-d', path], capture_output=True, check=True).stdout.decode().split('\n')
    ret = set()
    for raw_name in raw_names:
        # "linux-vdso.so.1 (0x00007fcd35d27000)". No point bundling these.
        if '=>' not in raw_name:
            continue
        row = raw_name.strip()
        # A proper row looks like "libc.so.6 => /lib64/libc.so.6 (0x00007fcd35a9b000)"
        # The first element is the file name. The third element is the full path if found.
        row_elems = row.split(" ")
        # "libmpv.so.2 => not found". This... shouldn't happen if we are recursive enough?
        if 'not found' in row:
            print(f'WARNING: {row_elems[0]} not found')
            continue
        ret.add(row_elems[2])
    return ret

def process_libdir(path):
    ret = set()
    for lib in os.listdir(path):
        if lib in SKIP_LIBS:
            continue
        ret = ret.union(process_file(path + '/' + lib))
    return ret

# GTK deps are generally available on host, so we exclude them from the bundle.
gtk_deps = process_file('build/linux/x64/release/bundle/lib/libflutter_linux_gtk.so')

# Direct deps of executable
direct_deps = process_file('build/linux/x64/release/bundle/matter')
for dep in direct_deps:
    shutil.copy2(dep, 'build/custom/linux-appimage/opt/matter/lib/')

lib_deps = process_libdir('build/linux/x64/release/bundle/lib')
# Deps of libs only referenced by executable
indirect_deps = process_libdir('build/custom/linux-appimage/opt/matter/lib/')

extra_deps = process_file('build/linux/x64/release/bundle/matter').union(lib_deps).union(indirect_deps).difference(gtk_deps)

for dep in extra_deps:
    # Skips dependencies already copied in.
    if 'build/custom/linux-appimage/opt/matter/lib/' not in dep:
        shutil.copy2(dep, 'build/custom/linux-appimage/opt/matter/lib/')
