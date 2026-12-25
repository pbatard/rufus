# Package a local Homebrew QEMU runtime, resolving non-system loader paths.
from pathlib import Path
import os,shutil,subprocess as sp,glob
base=Path(__file__).resolve().parent
tmp=base.parent
tools=base/'Tools'
def bottle(name):
 return next((tmp/'cache/downloads').glob('*--'+name+'--*.gz'))
def unpack(n,*paths):
 sp.run(['tar','xf',str(bottle(n))]+[n+'/*/'+s for s in paths],cwd=tmp,check=True)
for n in ['capstone','pixman','snappy','libslirp','vde','dtc','ncurses']:
 unpack(n,'lib/*.dylib')
unpack('qemu','bin/qemu-system-x86_64','share/qemu/bios-256k.bin','share/qemu/vgabios-stdvga.bin','share/qemu/kvmvapic.bin','share/qemu/linuxboot_dma.bin')
for f in (tmp/'qemu').glob('*/share/qemu/*.bin'): shutil.copy(f,base/'Resources'/f.name)
seen=set()
def stage(original,name):
 if name in seen: return
 seen.add(name)
 path=tools/name
 shutil.copyfile(original,path)
 path.chmod(0o755)
 changes=[]
 for line in sp.check_output(['otool','-L',path]).decode().splitlines()[1:]:
  lib=line.strip().split(' ')[0]
  if not lib.startswith('@@HOMEBREW_PREFIX@@'): continue
  pkg,rest=lib.split('/opt/')[1].split('/',1)
  new='/opt/homebrew/opt/'+pkg+'/'+rest
  if not os.path.exists(new):
   target=Path(rest).name
   if target !='libssh.4.dylib': stage(next((tmp/pkg).glob('*/'+rest)),target)
   new='@loader_path/'+target
  changes+=['-change',lib,new]
 if name.endswith('.dylib'):changes+=['-id','@loader_path/'+name]
 sp.run(['install_name_tool']+changes+[path],check=True)
 sp.run(['codesign','-fs','-',path],check=True)
stage(next((tmp/'qemu').glob('*/bin/qemu-system-x86_64')),'qemu-system-x86_64')
