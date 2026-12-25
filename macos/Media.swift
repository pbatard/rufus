// GPL-3.0-or-later. All formatting helpers operate on private staging files as the signed-in user.
import Foundation
import CryptoKit
import Darwin

let MiB:Int64=1048576
func tool(_ name:String)->String {
    let app=Bundle.main.bundleURL.pathExtension=="app"
    return (app ? Bundle.main.executableURL!.deletingLastPathComponent() : Bundle.main.bundleURL.appendingPathComponent("Tools")).appendingPathComponent(name).path
}
func requireSpace(_ dir:URL,_ count:Int64)throws {
    let free=Int64(try dir.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0)
    guard free>count+256*MiB else {throw Failure("This operation needs about \(sizeText(count+256*MiB)) free on the Mac. Only \(sizeText(free)) is available. The USB has not been written.")}
}
func sparse(_ url:URL,_ bytes:Int64)throws {
    guard bytes>0,!fm.fileExists(atPath:url.path),fm.createFile(atPath:url.path,contents:nil) else {throw Failure("Cannot create the temporary image.")}
    let handle=try FileHandle(forWritingTo:url)
    defer {try? handle.close()}
    try handle.truncate(atOffset:UInt64(bytes))
}
func patch(_ file:URL,_ offset:Int64,_ data:Data)throws {
    let f=try FileHandle(forWritingTo:file);defer{try? f.close()}
    try f.seek(toOffset:UInt64(offset));try f.write(contentsOf:data)
}
func insert(_ source:URL,_ target:URL,_ start:Int64,skip:Int64=0,count:Int64?=nil)throws {
    let a=try FileHandle(forReadingFrom:source),b=try FileHandle(forWritingTo:target)
    defer {try? a.close();try? b.close()}
    let length=try fileLength(source)
    let n=skip+(count ?? (length-skip))
    guard n<=length,skip>=0,n>skip,n-skip+start <= (try fileLength(target)) else {throw Failure("Partition exceeds image bounds.")}
    var pos:Int64=skip
    while pos<n {
        let data=lseek(a.fileDescriptor,pos,SEEK_DATA)
        if data<0 && errno==ENXIO {break}
        var end=n
        if data>=0 {
            if data>=n {break}
            pos=data
            let hole=lseek(a.fileDescriptor,pos,SEEK_HOLE)
            if hole>pos {end=min(hole,n)}
        }
        try a.seek(toOffset:UInt64(pos));try b.seek(toOffset:UInt64(start+pos-skip))
        while pos<end {
            try stopCheck()
            guard let bytes=try a.read(upToCount:Int(min(end-pos,4*MiB))),!bytes.isEmpty else {throw Failure("Unexpected end of partition.")}
            try b.write(contentsOf:bytes);pos+=Int64(bytes.count)
        }
    }
}
extension Data {
    mutating func putLE(_ p:Int,_ v:Int64,_ n:Int) {
        for i in 0..<n {self[p+i]=UInt8(truncatingIfNeeded:v>>(8*i))}
    }
    mutating func guid(_ p:Int,_ value:String=UUID().uuidString) {
        let u=UUID(uuidString:value)!.uuid
        let a=Swift.withUnsafeBytes(of:u){Array($0)}
        for (i,j) in [3,2,1,0,5,4,7,6,8,9,10,11,12,13,14,15].enumerated(){self[p+i]=a[j]}
    }
    var gptCRC:Int64 {
        var x:UInt32=0xffffffff
        for b in self {x ^= UInt32(b);for _ in 0..<8 {x=(x>>1)^((x&1)==0 ? 0 : 0xedb88320)}}
        return Int64(~x)
    }
}
struct Slice {
    let file:URL,start:Int64,length:Int64,kind:Int64
    var end:Int64 {start+length-1}
}
func table(_ dest:URL,_ slices:[Slice],_ gpt:Bool,_ active:Bool)throws {
    let sectors=try fileLength(dest)/512
    guard sectors>70000,sectors<4294967296,!slices.isEmpty,slices.count<=4 else {throw Failure("Unsupported disk size or partition count.")}
    var previous:Int64=33
    for p in slices {
        guard p.start>previous,p.length>0,p.end<sectors-33,(try fileLength(p.file))==512*p.length else {throw Failure("Partition geometry mismatch.")}
        previous=p.end
    }
    var block=Data(count:512)
    if active && !gpt {block.replaceSubrange(0..<440,with:try asset("mbr_syslinux.bin"))}
    block.putLE(440,Int64.random(in:1...0xffffffff),4);block.putLE(510,0xaa55,2)
    func entry(_ i:Int,_ start:Int64,_ length:Int64,_ type:Int64,_ boot:Bool){
        let p=446+i*16
        func chs(_ s:Int64)->Int64 {
            let cyl=s/(255*63)
            if cyl>1023{return 0xfffffe}
            let head=(s/63)%255,sec=(s%63)+1
            return head | ((sec | ((cyl>>2)&192))<<8) | ((cyl&255)<<16)
        }
        block[p]=boot ? 128:0;block.putLE(p+1,chs(start),3);block.putLE(p+4,type,1);block.putLE(p+5,chs(start+length-1),3)
        block.putLE(p+8,start,4);block.putLE(p+12,length,4)
    }
    if gpt {
        entry(0,1,sectors-1,238,false)
        var map=Data(count:16384)
        for (i,p) in slices.enumerated() {
            let offset=i*128
            let type=p.kind==239 ? "C12A7328-F81F-11D2-BA4B-00A0C93EC93B" : p.kind==131 ? "0FC63DAF-8483-4772-8E79-3D69D8477DE4" : "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"
            map.guid(offset,type);map.guid(offset+16);map.putLE(offset+32,p.start,8);map.putLE(offset+40,p.end,8)
        }
        let uuid=UUID().uuidString
        for primary in [true,false] {
            let here:Int64=primary ? 1:sectors-1, there:Int64=primary ? sectors-1:1,location:Int64=primary ? 2:sectors-33
            var h=Data(count:512);h.replaceSubrange(0..<8,with:"EFI PART".utf8)
            h.putLE(8,65536,4);h.putLE(12,92,4);h.putLE(24,here,8);h.putLE(32,there,8);h.putLE(40,34,8);h.putLE(48,sectors-34,8)
            h.guid(56,uuid);h.putLE(72,location,8);h.putLE(80,128,4);h.putLE(84,128,4);h.putLE(88,map.gptCRC,4);h.putLE(16,h.prefix(92).gptCRC,4)
            try patch(dest,here*512,h);try patch(dest,location*512,map)
        }
    } else {
        for (i,p) in slices.enumerated(){entry(i,p.start,p.length,p.kind,active && i==0)}
    }
    try patch(dest,0,block)
}
func extFormat(_ file:URL,_ fs:String,_ label:String,_ folder:URL?=nil)throws {
    var args=["-F","-q","-t",fs,"-L",label,"-m","0","-E","nodiscard,lazy_itable_init=1,lazy_journal_init=1"]
    if let folder {args+=["-d",folder.path]}
    try run(tool("mke2fs"),args+[file.path])
}
func mtools(_ image:URL,_ cmd:String,_ args:[String])throws {
    try run(tool("mtools"),["-c",cmd,"-i",image.path]+args)
}
func biosCode(_ file:URL,_ ntfs:Bool)throws {
    if ntfs {
        try patch(file,0,asset("br_ntfs_0x0.bin"));try patch(file,84,asset("br_ntfs_0x54.bin"))
        let f=try FileHandle(forReadingFrom:file);defer{try? f.close()}
        try patch(file,imageSize(file)-512,f.read(upToCount:512)!)
    } else {
        for base:Int64 in [0,3072] {
            try patch(file,base,asset("br_fat32_0x0.bin"))
            for offset in [82,1008,6144] {
                try patch(file,base+Int64(offset),asset("br_fat32nt_0x"+String(offset,radix:16)+".bin"))
            }
        }
    }
}
struct Files {
    var paths=[String:URL]()
    var keys:[String] {paths.keys.sorted()}
    var dirs:[String] {
        var found=Set<String>()
        for file in paths.keys {
            var parts=file.split(separator:"/").dropLast()
            while !parts.isEmpty {found.insert(parts.joined(separator:"/"));parts=parts.dropLast()}
        }
        return found.sorted()
    }
    mutating func put(_ path:String,_ data:Data,_ tmp:URL)throws {
        let out=tmp.appendingPathComponent(UUID().uuidString)
        try data.write(to:out);paths[path]=out
    }
    mutating func validateEFI(_ tmp:URL)throws {
        for arch in ["x64","aa64","ia32"] {
            let name="efi/boot/boot"+arch+".efi"
            if let original=paths[name] {
                paths["efi/boot/boot"+arch+"_original.efi"]=original
                try put(name,asset("boot"+arch+".efi"),tmp)
            }
        }
        var sums="",count=0
        for key in keys where key != "md5sum.txt" {
            let f=try FileHandle(forReadingFrom:paths[key]!)
            var hash=Insecure.MD5()
            while let b=try f.read(upToCount:1048576),!b.isEmpty {try stopCheck();hash.update(data:b);count+=b.count}
            try f.close()
            sums+=hash.finalize().map{String(format:"%02x",$0)}.joined()+"  ./"+key+"\n"
        }
        try put("md5sum.txt",Data(("# md5sum_totalbytes = 0x"+String(count,radix:16)+"\n"+sums).utf8),tmp)
    }
    func writeNT(_ file:URL,_ tmp:URL)throws {
        let list=tmp.appendingPathComponent("manifest")
        var data=Data()
        for dir in dirs {data.append(contentsOf:("/"+dir+"\0\0").utf8)}
        for key in keys {data.append(contentsOf:("/"+key+"\0"+paths[key]!.path+"\0").utf8)}
        try data.write(to:list);try run(tool("ntree"),[file.path,list.path])
    }
    func writeFAT(_ file:URL,_ report:Report)throws {
        for d in dirs {try stopCheck();try mtools(file,"mmd",["::/"+d])}
        for (i,k) in keys.enumerated() {
            try stopCheck()
            if i%20==0 {report("Copying installer files",Double(i)/Double(paths.count))}
            try mtools(file,"mcopy",["-o",paths[k]!.path,"::/"+k])
        }
    }
}

func isoLabel(_ iso:URL)->String? {
    guard let d=try? readAt(iso,32768,72),d[0]==1,d[1..<6].elementsEqual("CD001".utf8) else {return nil}
    let s=String(decoding:d[40..<72],as:UTF8.self).trimmingCharacters(in:CharacterSet(charactersIn:" \0"))
    return s.isEmpty ? nil:s
}
// Many live systems find their boot media by the ISO's volume label. Point their menus at the USB label.
// Same menu keywords as fix_config in Rufus src/iso.c.
func relabel(_ files:inout Files,_ old:String?,_ new:String,_ tmp:URL)throws {
    guard let old,old != new else {return}
    func escaped(_ s:String)->String {s.replacingOccurrences(of:" ",with:"\\x20")}
    let words:Set<String>=["options","append","linux","linuxefi","$linux","search","for"]
    let forms=Set([old,escaped(old)]).map{NSRegularExpression.escapedPattern(for:$0)}.joined(separator:"|")
    let match=try NSRegularExpression(pattern:"(?<![A-Za-z0-9_.-])(?:"+forms+")(?![A-Za-z0-9_.-])")
    var changed=Set<String>()
    for key in files.keys where [".cfg",".conf"].contains(where:{key.lowercased().hasSuffix($0)}) {
        let u=files.paths[key]!
        guard (try u.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0)<4*1024*1024,let s=try? String(contentsOf:u,encoding:.utf8) else {continue}
        let result=s.components(separatedBy:"\n").map{line->String in
            guard let word=line.split(whereSeparator:{$0==" " || $0=="\t"}).first?.lowercased(),words.contains(word) else {return line}
            let value=NSRegularExpression.escapedTemplate(for:word=="search" ? new:escaped(new))
            return match.stringByReplacingMatches(in:line,range:NSRange(line.startIndex...,in:line),withTemplate:value)
        }.joined(separator:"\n")
        if result != s {try files.put(key,Data(result.utf8),tmp);changed.insert(key.lowercased())}
    }
    guard !changed.isEmpty else {return}
    for key in files.keys where key.lowercased()=="md5sum.txt" {
        guard let text=try? String(contentsOf:files.paths[key]!,encoding:.utf8) else {continue}
        let kept=text.components(separatedBy:"\n").filter{line in !changed.contains{line.lowercased().hasSuffix("/"+$0)}}
        try files.put(key,Data(kept.joined(separator:"\n").utf8),tmp)
    }
}

func linuxFiles(_ root:URL,_ tmp:URL,_ persistent:Bool,_ bios:Bool=false)throws->(Files,String) {
    var files=Files(),seen=Set<String>(),patched=false
    func visit(_ dir:URL,_ prefix:String)throws {
        for u in try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil) {
            let name=u.lastPathComponent,key=prefix+name
            let v=try u.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey])
            if v.isSymbolicLink==true {continue}
            guard !name.contains(where:{"\\:*?\"<>|\r\n".contains($0)}),seen.insert(key.lowercased()).inserted else {throw Failure("Incompatible path in Linux ISO: "+key)}
            if v.isDirectory==true {try visit(u,key+"/")}
            else if v.isRegularFile==true {files.paths[key]=u}
        }
    }
    try visit(root,"")
    guard bios || !seen.isDisjoint(with:["efi/boot/bootx64.efi","efi/boot/bootia32.efi","efi/boot/bootaa64.efi"]) else {throw Failure("No UEFI bootloader. Use DD mode for a hybrid ISO.")}
    let casper=seen.contains("casper"),debian=seen.contains("live")
    if persistent {
        guard casper || debian else {throw Failure("Persistence requires a Casper or Debian Live ISO.")}
        for key in files.keys where key.lowercased().hasSuffix(".cfg") {
            let u=files.paths[key]!
            guard (try u.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0)<4*1024*1024,let s=try? String(contentsOf:u,encoding:.utf8) else {continue}
            let word=casper ? "persistent":"persistence"
            let lines=s.components(separatedBy:"\n").map{line->String in
                let t=line.trimmingCharacters(in:.whitespaces)
                guard (t.hasPrefix("linux ") || t.hasPrefix("linux\t") || t.hasPrefix("linuxefi ") || t.hasPrefix("append ")),line.contains("/casper/") || line.contains("/live/") || line.contains("boot=live") else{return line}
                patched=true
                if line.contains(" "+word+" "){return line}
                if let r=line.range(of:" --"){return String(line[..<r.lowerBound])+" "+word+line[r.lowerBound...]}
                return line+" "+word
            }
            let result=lines.joined(separator:"\n")
            if result != s {try files.put(key,Data(result.utf8),tmp)}
        }
        guard patched else {throw Failure("Could not locate a compatible Linux boot menu. Choose extraction without persistence or DD mode.")}
        for key in files.keys where key.lowercased()=="md5sum.txt" {
            if let text=try? String(contentsOf:files.paths[key]!,encoding:.utf8) {
                let filtered=text.components(separatedBy:"\n").filter{!$0.lowercased().hasSuffix(".cfg")}.joined(separator:"\n")
                try files.put(key,Data(filtered.utf8),tmp)
            }
        }
    }
    return (files,casper ? "writable":"persistence")
}
func makeDisk(_ capacity:Int64,_ root:URL?,_ o:Options,_ tmp:URL,_ report:Report,_ isoLabel:String?=nil)throws->URL {
    guard capacity>=128*MiB,capacity%512==0,capacity<2199023255552 else {throw Failure("This format needs a 128 MiB to 2 TiB disk with 512-byte sectors.")}
    let win=o.mode == .iso && o.windows,linux=o.mode == .iso && o.linux
    let nt=o.fs=="NTFS",bootNT=nt && (win || linux)
    let start:Int64=o.legacy && !o.gpt ? 63:2048
    let limit=(capacity/512-34)/2048*2048
    var files=Files(),label="",parts=[Slice]()
    var loader:LinuxBIOS?
    if let root,win {
        let installer=try Installer(root,ntfs:nt)
        for (k,n) in installer.files {
            let path=k.lowercased(),u=root.appendingPathComponent(k)
            if !nt && n>=4294967296 {
                try requireSpace(tmp,n*3)
                report("Splitting install.wim…",nil)
                let split=tmp.appendingPathComponent("split")
                try fm.createDirectory(at:split,withIntermediateDirectories:false)
                let first=split.appendingPathComponent("install.swm")
                try run(wim,["split",u.path,first.path,"3800"])
                try run(wim,["verify",first.path,"--ref="+split.path+"/install*.swm"])
                for part in try fm.contentsOfDirectory(at:split,includingPropertiesForKeys:nil) {files.paths["sources/"+part.lastPathComponent]=part}
            } else {files.paths[path]=u}
        }
        if o.bios && files.paths["bootmgr"]==nil {throw Failure("The ISO has no BIOS bootmgr. Select UEFI.")}
        for (path,url) in try windowsChanges(o,installer,tmp) {files.paths[path.lowercased()]=url}
    } else if let root,linux {
        (files,label)=try linuxFiles(root,tmp,o.persist,o.bios)
        try relabel(&files,isoLabel,o.label,tmp)
        if o.bios {loader=try LinuxBIOS.plan(&files,nt)}
    }
    if o.icon && !o.fs.hasPrefix("ext") && o.fs != "UDF" {
        try files.put("rufus.ico",asset("rufus.ico"),tmp);try files.put("autorun.inf",o.autorun,tmp)
    }
    if win && o.validation {report("Computing runtime checksums…",nil);try files.validateEFI(tmp)}
    var used:Int64=0
    for u in files.paths.values {
        let n=Int64(try u.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0)
        if n>=4294967296 && !nt {throw Failure("A file exceeds FAT32’s limit. Use NTFS or DD mode.")}
        used+=((n+32767)/32768)*32768
    }
    let tail=bootNT ? 2048:0
    let stop=limit-Int64(tail)
    let persistent=linux && o.persist
    let end=persistent ? ((used+max(128*MiB,used/12)+MiB-1)/MiB)*2048+2048 : stop-(win && o.legacy && !bootNT ? 63:0)
    guard end<=stop,(!persistent || stop-end>=262144),used+48*MiB<(end-start)*512 else {throw Failure("Insufficient space for the selected filesystem and partitions.")}
    try requireSpace(tmp,used*2+max(64*MiB,capacity/100))
    let first=tmp.appendingPathComponent("primary.img"),disk=tmp.appendingPathComponent("media.img")
    try sparse(first,(end-start)*512)
    report("Preparing "+o.fs+" filesystem…",nil)
    var kind:Int64=7
    if nt {
        var args=["-Q","-F","-L",o.label,"-s","512","-p",String(start),"-H","255","-S","63"]
        if o.cluster>0 {args+=["-c",String(o.cluster)]}
        try run(tool("mkntfs"),args+[first.path])
        if !files.paths.isEmpty {report("Building NTFS file tree…",nil);try files.writeNT(first,tmp)}
    } else if o.fs.hasPrefix("ext") {
        kind=131;try extFormat(first,o.fs,o.label)
    } else if o.fs=="UDF" {
        try run("/sbin/newfs_udf",["-b","512","-v",o.label,first.path])
    } else {
        kind=12
        var args=["-F","-H",String(start),"-h","255","-n","63","-v",o.label]
        if o.cluster>0 {args+=["-c",String(o.cluster/512)]}
        try mtools(first,"mformat",args+["::"])
        try loader?.install(first,tmp)
        try files.writeFAT(first,report)
    }
    if win && o.bios {try biosCode(first,nt)}
    parts.append(Slice(file:first,start:start,length:end-start,kind:kind))
    if persistent {
        report("Creating Linux persistence partition…",nil)
        let ext=tmp.appendingPathComponent("persist.img"),folder=tmp.appendingPathComponent("seed")
        try sparse(ext,(stop-end)*512)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        if label=="persistence" {try Data("/ union\n".utf8).write(to:folder.appendingPathComponent("persistence.conf"))}
        try extFormat(ext,"ext4",label,folder)
        parts.append(Slice(file:ext,start:end,length:stop-end,kind:131))
    }
    if win && o.legacy && !o.gpt {
        let extra=tmp.appendingPathComponent("legacy.img")
        try sparse(extra,63*512)
        let endOfMain=parts[0].end
        guard endOfMain+64<capacity/512-33 else {throw Failure("No space for legacy BIOS track.")}
        if !bootNT {parts.append(Slice(file:extra,start:endOfMain+1,length:63,kind:234))}
    }
    if bootNT {parts.append(Slice(file:resources.appendingPathComponent("uefi-ntfs.img"),start:stop,length:2048,kind:239))}
    try sparse(disk,capacity)
    try table(disk,parts,o.gpt,(win || linux) && o.bios)
    if case .grub?=loader {
        let core=try asset("core.img")
        guard core.count+512<=Int(start)*512 else {throw Failure("GRUB needs an aligned partition. Disable legacy BIOS fixes.")}
        try patch(disk,0,asset("boot.img").prefix(440))
        try patch(disk,512,core)
    }
    report("Assembling partitions…",nil)
    for p in parts {try insert(p.file,disk,p.start*512)}
    return disk
}
func convert(_ input:URL,_ output:URL,_ from:String,_ to:String,_ limit:Int64)throws {
    let q=tool("qemu-img")
    let meta=try run(q,["info","-f",from,"--output=json",input.path])
    guard let json=try JSONSerialization.jsonObject(with:meta) as? Info,let length=json["virtual-size"] as? Int64,length>0,length<=limit,json["backing-filename"]==nil else {throw Failure("Virtual disk is too large or has a backing file. Use a standalone VHD or VHDX.")}
    guard !fm.fileExists(atPath:output.path) else {throw Failure("Choose a new filename.")}
    var args=["convert","-f",from,"-O",to]
    if to=="vpc" {args+=["-o","subformat=fixed,force_size=on"]}
    try run(q,args+[input.path,output.path])
    do {try run(q,["compare","-f",from,"-F",to,input.path,output.path])}
    catch {throw Failure("Virtual disk comparison failed: "+error.localizedDescription)}
}
func saveBackup(_ drive:Drive,_ output:URL,_ report:Report)throws {
    let ext=output.pathExtension.lowercased()
    if ext=="img" || ext=="raw" || ext=="bin" || ext.isEmpty {try backup(drive,output);return}
    guard ext=="vhd" || ext=="vhdx" else {throw Failure("Choose .img, .vhd or .vhdx.")}
    let dir=output.deletingLastPathComponent().resolvingSymlinksInPath()
    guard !fm.fileExists(atPath:output.path),try dir.resourceValues(forKeys:[.volumeIsInternalKey]).volumeIsInternal==true else {throw Failure("Choose a new filename on the internal drive.")}
    try requireSpace(dir,drive.bytes*2+128*MiB)
    let tmp=dir.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:tmp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    defer {try? fm.removeItem(at:tmp)}
    let raw=tmp.appendingPathComponent("backup.img"),converted=tmp.appendingPathComponent("converted."+ext)
    try backup(drive,raw)
    report("Converting and checking "+ext.uppercased()+"…",nil)
    try convert(raw,converted,"raw",ext=="vhd" ? "vpc":"vhdx",drive.bytes)
    try fm.moveItem(at:converted,to:output)
}
func testPattern(_ count:Int64)->String {
    """
    set -o pipefail
    check
    exec 3<>"/dev/r$d"
    check
    expected=$(/usr/bin/head -c \(count) /dev/urandom | /usr/bin/tee /dev/fd/3 | /usr/bin/shasum -a 256)
    exec 3>&-
    /bin/sync
    check
    observed=$(/bin/dd if="/dev/r$d" bs=4m | /usr/bin/shasum -a 256)
    [ "$expected" = "$observed" ] || { echo 'Full capacity test failed. Possible bad sectors or incorrect capacity.' >&2; exit 1; }
    """
}

// Stage optional Windows Setup changes before any destructive disk operation.
func windowsChanges(_ o:Options,_ installer:Installer,_ tmp:URL)throws->[String:URL] {
    guard o.hasAnswer else {return [:]}
    let names=installer.files.map{$0.0.lowercased()}
    let panther="sources/$OEM$/$$/Panther/unattend.xml"
    guard !names.contains("autounattend.xml"),!names.contains(panther.lowercased()) else {throw Failure("The installer already contains an answer file. Clear the setup preferences.")}
    let arch=names.contains("efi/boot/bootaa64.efi") ? "arm64":names.contains("efi/boot/bootx64.efi") ? "amd64":"x86"
    let bytes=try o.answer(arch),answer=tmp.appendingPathComponent("Autounattend.xml")
    try bytes.write(to:answer)
    if o.custom != nil {return ["autounattend.xml":answer]}
    if !o.lab {return [panther:answer]}
    guard let original=installer.files.first(where:{$0.0.lowercased()=="sources/boot.wim"}) else {throw Failure("Missing Windows PE boot image.")}
    try requireSpace(tmp,original.1+32*MiB)
    let target=tmp.appendingPathComponent("boot.wim")
    try fm.copyItem(at:installer.root.appendingPathComponent(original.0),to:target)
    try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:target.path)
    let meta=String(decoding:try run(wim,["info",target.path]),as:UTF8.self)
    func number(_ prefix:String)->Int {
        let line=meta.components(separatedBy:"\n").first{$0.hasPrefix(prefix)} ?? ""
        return Int(line.dropFirst(prefix.count).trimmingCharacters(in:.whitespaces)) ?? 0
    }
    let index=number("Boot Index:")>0 ? number("Boot Index:"):min(2,number("Image Count:"))
    guard index>0,!answer.path.contains("\"") else {throw Failure("Cannot select a Windows PE image.")}
    try run(wim,["update",target.path,String(index),"--command=add \""+answer.path+"\" /Autounattend.xml"])
    let check=try run(wim,["extract",target.path,String(index),"/Autounattend.xml","--to-stdout","--quiet"])
    guard check==bytes else {throw Failure("Could not verify the updated boot.wim.")}
    return ["sources/boot.wim":target]
}
func mountInstaller(_ image:URL,_ tmp:URL,_ linux:Bool,_ body:(URL)throws->URL)throws->URL {
    var didMount=false
    do {
        return try mounted(image){ root in
            didMount=true
            return try body(root)
        }
    } catch {
        guard linux && !didMount else {throw error}
        let dir=tmp.appendingPathComponent("iso")
        try requireSpace(tmp,try inputSize(image)*3)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        try run("/usr/bin/bsdtar",["-xf",image.path,"-C",dir.path,"--no-same-owner","--no-same-permissions"])
        return try body(dir)
    }
}

enum LinuxBIOS {
    case syslinux(String,Int),grub
    static func plan(_ files:inout Files,_ nt:Bool)throws->LinuxBIOS {
        let lookup=Dictionary(uniqueKeysWithValues:files.keys.map{($0.lowercased(),$0)})
        if lookup["boot/grub/i386-pc/normal.mod"] != nil && lookup["boot/grub/grub.cfg"] != nil {return .grub}
        guard !nt else {throw Failure("Syslinux requires FAT32. GRUB needs /boot/grub/i386-pc/normal.mod in the ISO.")}
        let choices=["syslinux.cfg","syslinux/syslinux.cfg","isolinux/isolinux.cfg","boot/isolinux/isolinux.cfg","boot/syslinux/syslinux.cfg","isolinux.cfg"]
        guard let key=choices.compactMap({lookup[$0]}).first,let url=files.paths[key] else {throw Failure("No compatible BIOS boot menu was found. Use UEFI or DD mode.")}
        let folder=key.split(separator:"/").dropLast().joined(separator:"/")
        let prefix=folder.isEmpty ? "":folder+"/"
        let version=lookup[(prefix+"ldlinux.c32").lowercased()] != nil ? 6:4
        if lookup[(prefix+"syslinux.cfg").lowercased()]==nil {files.paths[prefix+"syslinux.cfg"]=url}
        if let existing=lookup["ldlinux.sys"] {files.paths.removeValue(forKey:existing)}
        return .syslinux("/"+folder,version)
    }
    func install(_ file:URL,_ tmp:URL)throws {
        guard case let .syslinux(folder,v)=self else{return}
        let base="ldlinux_v"+String(v)
        let source=resources.appendingPathComponent(base+".sys")
        let boot=resources.appendingPathComponent(base+".bss")
        let placeholder=tmp.appendingPathComponent("ldlinux.sys")
        let count=((try fileLength(source))+511)/512+2
        try Data(count:Int(count)*512).write(to:placeholder)
        try mtools(file,"mcopy",[placeholder.path,"::/LDLINUX.SYS"])
        try run(tool("syslinux-patch"),[file.path,source.path,boot.path,folder])
        try mtools(file,"mattrib",["+h","+s","+r","::/LDLINUX.SYS"])
    }
}
