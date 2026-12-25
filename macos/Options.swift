// Unofficial macOS port. GPL-3.0-or-later. Based on pbatard/rufus 067e3d3.
import Foundation
import CryptoKit

let resources=Bundle.main.resourceURL!.appendingPathComponent(Bundle.main.bundleURL.pathExtension=="app" ? "" : "Resources")
var stopFlag=Progress(totalUnitCount:1)
func stopCheck() throws {if stopFlag.isCancelled {throw Failure("Cancelled. The destination may be incomplete.")}}
func asset(_ name:String)throws->Data {try Data(contentsOf:resources.appendingPathComponent(name))}
func digest(_ url:URL,_ report:Report,_ extra:Bool=true)throws->String {
    let size=try inputSize(url),f=try FileHandle(forReadingFrom:url)
    defer {try? f.close()}
    var md5=Insecure.MD5(),sha1=Insecure.SHA1(),sha256=SHA256(),sha512=SHA512(),total=0
    while let bytes=try f.read(upToCount:4194304),!bytes.isEmpty {
        try stopCheck()
        md5.update(data:bytes);sha1.update(data:bytes);sha256.update(data:bytes);if extra {sha512.update(data:bytes)}
        total+=bytes.count;report("Computing checksums",Double(total)/Double(size))
    }
    func hex<D:Digest>(_ d:D)->String { d.map{String(format:"%02x",$0)}.joined() }
    return "MD5\n"+hex(md5.finalize())+"\n\nSHA-1\n"+hex(sha1.finalize())+"\n\nSHA-256\n"+hex(sha256.finalize())+(extra ? "\n\nSHA-512\n"+hex(sha512.finalize()):"")
}
enum Mode:Int {case none,iso,dos,msdos}
struct Options {
    var mode:Mode = .iso
    var portable=false,ffu=false,edition=1
    var peISO:URL?,workVolume:URL?
    var windows=false,gpt=false,quick=true,icon=true,scan=false,passes=1,cluster=0
    var label="WINSETUP",fs="FAT32"
    var validation=false,privacy=false,offline=false,regional=false
    var linux=false,persist=false,bios=false,legacy=false,lab=false
    var dosSource:URL?
    var custom:URL?
    var hasAnswer:Bool {offline || privacy || regional || lab || custom != nil}
    var rawMode:Bool {mode == .iso && !windows && !linux}
    var staged:Bool {
        if mode == .dos || mode == .msdos || rawMode {return false}
        return (mode == .iso && (linux || bios)) || !["FAT32","ExFAT"].contains(fs) || (fs=="FAT32" && cluster>0)
    }
    func answer(_ arch:String)throws->Data {
        if let custom {
            guard try imageSize(custom)<4*1048576 else {throw Failure("Answer file must be under 4 MiB.")}
            let data=try Data(contentsOf:custom)
            let parser=XMLParser(data:data)
            parser.shouldResolveExternalEntities=false
            guard parser.parse(),String(decoding:data,as:UTF8.self).contains("<unattend") else {throw Failure("Select a valid UTF-8 Windows answer file.")}
            return data
        }
        return Data(xml(arch).utf8)
    }
    func validate()throws {
        if rawMode {return}
        guard label.range(of:"^[A-Z0-9_ -]{1,11}$",options:.regularExpression) != nil,label.first != " ",label.last != " " else {throw Failure("Use 1–11 letters, digits, spaces, underscores or hyphens for the volume label.")}
    }
    func xml(_ arch:String)->String {
        let locale=Locale.current.identifier.split(separator:"@").first!.replacingOccurrences(of:"_",with:"-")
        let base="processorArchitecture=\"\(arch)\" publicKeyToken=\"31bf3856ad364e35\" language=\"neutral\" versionScope=\"nonSxS\""
        var s="<?xml version=\"1.0\" encoding=\"utf-8\"?><unattend xmlns=\"urn:schemas-microsoft-com:unattend\"><settings pass=\"oobeSystem\">"
        if lab || offline {
            func commands(_ pass:String,_ module:String,_ paths:[String])->String {
                var xml="<settings pass=\"\(pass)\"><component name=\"Microsoft-Windows-\(module)\" \(base) xmlns:wcm=\"http://schemas.microsoft.com/WMIConfig/2002/State\"><RunSynchronous>"
                for (i,path) in paths.enumerated() {xml+="<RunSynchronousCommand wcm:action=\"add\"><Order>\(i+1)</Order><Path>\(path)</Path></RunSynchronousCommand>"}
                return xml+"</RunSynchronous></component></settings>"
            }
            var extra=""
            if lab {extra+=commands("windowsPE","Setup",["BypassTPMCheck","BypassSecureBootCheck","BypassRAMCheck"].map{"reg add HKLM\\SYSTEM\\Setup\\LabConfig /v "+$0+" /t REG_DWORD /d 1 /f"})}
            if offline {extra+=commands("specialize","Deployment",["reg add HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\OOBE /v BypassNRO /t REG_DWORD /d 1 /f"])}
            s=s.replacingOccurrences(of:"<settings",with:extra+"<settings")
            if !privacy && !offline && !regional {return s.components(separatedBy:"<settings pass=\"oobeSystem\">")[0]+"</unattend>"}
        }
        if regional {s+="<component name=\"Microsoft-Windows-International-Core\" \(base)><SystemLocale>\(locale)</SystemLocale><UserLocale>\(locale)</UserLocale></component>"}
        if privacy || offline {
            s+="<component name=\"Microsoft-Windows-Shell-Setup\" \(base)><OOBE>"
            if privacy {s+="<ProtectYourPC>3</ProtectYourPC>"}
            if offline {s+="<HideOnlineAccountScreens>true</HideOnlineAccountScreens><HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>"}
            s+="</OOBE></component>"
        }
        return s+"</settings></unattend>"
    }
    var autorun:Data {Data("[autorun]\r\nicon=RUFUS.ICO\r\nlabel=\(label)\r\n".utf8)}
}

// Construct a FAT32 volume with an active FreeDOS partition using Rufus's ms-sys boot records.
// Only materialize the occupied prefix. The volume occupies all addressable sectors.
func dosPrefix(_ size:Int64,_ o:Options)throws->Data {
    try o.validate()
    guard size>=134217728,size<=137438953472 else {throw Failure("FreeDOS requires a 128 MB to 128 GiB USB drive.")}
    let first=o.legacy ? 63:2048
    let count=Int(size/512)-first-(o.legacy ? 63:0)
    let c=o.cluster==0 ? (count<1100000 ? 1 : count<16777216 ? 8 : count<67108864 ? 32 : 64) : o.cluster/512
    let fat=(count-32+128*c+1)/(128*c+2),clusters=(count-32-2*fat)/c
    guard clusters>=65525,clusters<33000000 else {throw Failure("Select the default cluster size for this capacity.")}
    let boot=first*512, start=boot+32*512, root=start+fat*1024, unit=c*512
    var b=Data(count:root+unit)
    func put(_ offset:Int,_ x:Int,_ n:Int=4){for i in 0..<n {b[offset+i]=UInt8(truncatingIfNeeded:x>>(8*i))}}
    func copy(_ index:Int,_ data:Data){b.replaceSubrange(index..<(index+data.count),with:data)}
    func name(_ index:Int,_ s:String){copy(index,Data(s.padding(toLength:11,withPad:" ",startingAt:0).utf8))}
    copy(0,try asset("mbr_syslinux.bin"));put(440,Int.random(in:1...0x7fffffff));put(446,o.legacy ? 0x00010180:0x00202180);put(450,0xffffff0c);put(454,first);put(458,count);put(510,0xaa55,2)
    if o.legacy {put(466,0xea,1);put(470,first+count);put(474,63)}
    let code=o.mode == .msdos ? "br_fat32":"br_fat32fd"
    for (offset,file) in [(0,"br_fat32_0x0"),(82,code+"_0x52"),(1008,code+"_0x3f0")] {copy(boot+offset,try asset(file+".bin"))}
    func bp(_ i:Int,_ x:Int,_ n:Int=4){put(boot+i,x,n)}
    bp(11,512,2);bp(13,c,1);bp(14,32,2);bp(16,2,1);bp(21,248,1);bp(24,63,2);bp(26,255,2);bp(28,first);bp(32,count);bp(36,fat);bp(44,2);bp(48,1,2);bp(50,6,2);bp(64,128,1);bp(66,41,1);bp(67,Int.random(in:1...0x7fffffff));name(boot+71,o.label)
    bp(512,0x41615252);bp(996,0x61417272);bp(1000,0xffffffff);bp(1004,0xffffffff);bp(1020,0xaa550000)
    copy(boot+3072,b.subdata(in:boot..<(boot+1536)))
    put(start,0x0ffffff8);put(start+4,0xffffffff);put(start+8,0x0fffffff)
    name(root,o.label);put(root+11,8,1)
    var entries=[("KERNEL  SYS",try asset("KERNEL.SYS")),("COMMAND COM",try asset("COMMAND.COM"))]
    if o.mode == .msdos {
        guard let folder=o.dosSource else {throw Failure("Choose an MS-DOS system folder.")}
        entries=[]
        for (name,entry) in [("IO.SYS","IO      SYS"),("MSDOS.SYS","MSDOS   SYS"),("COMMAND.COM","COMMAND COM")] {
            let url=folder.appendingPathComponent(name).resolvingSymlinksInPath()
            guard try imageSize(url)<4*MiB else {throw Failure("Unexpected MS-DOS system file size.")}
            entries.append((entry,try Data(contentsOf:url)))
        }
    }
    if o.icon {entries += [("RUFUS   ICO",try asset("rufus.ico")),("AUTORUN INF",o.autorun)]}
    var next=3
    for (i,pair) in entries.enumerated(){
        let offset=root+32*(i+1),n=(pair.1.count+unit-1)/unit
        guard next+n<clusters+2 else {throw Failure("DOS system files exceed available space.")}
        name(offset,pair.0);put(offset+11,o.mode == .msdos && i<2 ? 7:32,1);put(offset+20,next>>16,2);put(offset+26,next,2);put(offset+28,pair.1.count)
        for j in 0..<n {put(start+4*(next+j),j==n-1 ? 0x0fffffff : next+j+1)}
        b.append(pair.1);b.append(Data(count:n*unit-pair.1.count));next+=n
    }
    bp(1000,clusters-next+2);bp(1004,next);bp(3072+1000,clusters-next+2);bp(3072+1004,next)
    copy(start+fat*512,b.subdata(in:start..<(start+fat*512)))
    return b
}
func expand(_ source:URL,_ dest:URL,_ maxSize:Int64)throws {
    let ext=source.pathExtension.lowercased()
    let p=Process(),pipe=Pipe()
    p.executableURL=URL(fileURLWithPath:ext=="gz" ? "/usr/bin/gzip" : ext=="bz2" ? "/usr/bin/bzip2" : "/usr/bin/unzip")
    if ["xz","zst","zstd","lzma"].contains(ext) {
        p.executableURL=URL(fileURLWithPath:["xz","lzma"].contains(ext) ? "/opt/homebrew/bin/xz":"/opt/homebrew/bin/zstd")
    }
    p.arguments=[ext=="zip" ? "-p" : "-dc",source.path]
    if ext=="7z" {
        let list=String(decoding:try run("/usr/bin/bsdtar",["-tf",source.path]),as:UTF8.self)
        guard list.split(separator:"\n").count==1 else {throw Failure("Choose a 7z archive with one disk image.")}
        p.executableURL=URL(fileURLWithPath:"/usr/bin/bsdtar")
        p.arguments=["-xOf",source.path]
    }
    if ext=="zip" {
        let list=String(decoding:try run("/usr/bin/unzip",["-Z1",source.path]),as:UTF8.self)
        guard list.split(separator:"\n").count==1 else {throw Failure("Choose a ZIP containing one disk image.")}
    }
    p.standardOutput=pipe;p.standardInput=FileHandle.nullDevice
    guard fm.createFile(atPath:dest.path,contents:nil) else {throw Failure("Cannot create temporary image.")}
    let file=try FileHandle(forWritingTo:dest)
    try p.run()
    defer {if p.isRunning {p.terminate()};try? file.close()}
    var total:Int64=0
    while let bytes=try pipe.fileHandleForReading.read(upToCount:1048576),!bytes.isEmpty {
        try stopCheck();total+=Int64(bytes.count)
        guard total<=maxSize else {throw Failure("Expanded image exceeds USB capacity or available scratch space.")}
        try file.write(contentsOf:bytes)
    }
    p.waitUntilExit()
    guard p.terminationStatus==0 else {throw Failure("Cannot decompress this image.")}
}
func backup(_ d:Drive,_ url:URL,external:Bool=false)throws {
    let dir=url.deletingLastPathComponent().resolvingSymlinksInPath()
    let v=try dir.resourceValues(forKeys:[.volumeIsInternalKey,.volumeAvailableCapacityKey])
    if external {try isolatedLocation(dir,d)}
    guard external || v.volumeIsInternal==true,Int64(v.volumeAvailableCapacity ?? 0)>d.bytes+100000000,!fm.fileExists(atPath:url.path) else {throw Failure("Choose an unused filename on the internal disk with \(sizeText(d.bytes)) free.")}
    try d.check()
    defer {_=try? run(diskutil,["mountDisk",d.id])}
    let command="set -o pipefail\n/bin/dd if=/dev/r$d bs=4m | /usr/bin/sudo -u '#\(getuid())' /bin/bash -c 'set -C; /bin/cat > \"$1\"' save "+quoted(url.path)
    try authorize(rawScript(d,url,d.bytes,operation:command))
    guard try fileLength(url)==d.bytes else {throw Failure("Incomplete backup.")}
}
func execute(_ d:Drive,_ image:URL?,_ o:Options,_ report:Report)throws {
    let activity=ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.idleSystemSleepDisabled],reason:"Creating USB media")
    defer {ProcessInfo.processInfo.endActivity(activity)}
    try o.validate();try d.check()
    guard try Bundle.main.bundleURL.resourceValues(forKeys:[.volumeIsInternalKey]).volumeIsInternal==true else {throw Failure("Run Rufus from the Mac’s internal drive.")}
    if o.mode == .iso {
        guard let image else {throw Failure("Select an image.")}
        _=try inputSize(image);try isolatedLocation(image,d)
    }
    let temp=(o.workVolume ?? fm.temporaryDirectory).appendingPathComponent(UUID().uuidString)
    try isolatedLocation(temp.deletingLastPathComponent(),d)
    try fm.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    defer {try? fm.removeItem(at:temp)}
    func capacityTest()throws {
        guard o.scan && o.passes==5 else {return}
        try d.check();try stopCheck()
        report("Writing and checking the full USB capacity…",nil)
        try authorize(rawScript(d,temp,0,operation:testPattern(d.bytes)))
        try d.check()
    }
    if o.scan && o.passes != 5 {
        report("Checking for unreadable blocks…",nil)
        try authorize(rawScript(d,temp,0,operation:"for ((i=0;i<\(o.passes);i++)); do check; /bin/dd if=/dev/r$d of=/dev/null bs=4m; done"))
        try stopCheck()
    }
    try stopCheck()
    func writeImage(_ path:URL)throws {
        try checkRaw(d,path)
        try capacityTest()
        try raw(d,path,report)
    }
    if let task=o.deployment {
        let built=try deploy(d,task,o,image,temp,report)
        try stopCheck();try isolatedLocation(built,d);try capacityTest()
        try d.check()
        guard try fileLength(built)==d.bytes else {throw Failure("Deployment image changed size.")}
        report("Writing and verifying "+task.rawValue+"…",nil)
        try authorize(rawScript(d,built,d.bytes))
    } else if o.staged {
        guard d.block==512 else {throw Failure("This layout needs a USB drive with 512-byte sectors.")}
        let disk:URL
        if o.mode == .iso,let image {
            report("Inspecting ISO…",nil)
            disk=try mountInstaller(image,temp,o.linux){try makeDisk(d.bytes,$0,o,temp,report)}
        } else {disk=try makeDisk(d.bytes,nil,o,temp,report)}
        try stopCheck();try writeImage(disk)
    } else if o.rawMode,let image {
        let ext=image.pathExtension.lowercased()
        if ["vhd","vhdx"].contains(ext) {
            report("Converting and verifying virtual disk…",nil)
            let out=temp.appendingPathComponent("converted.img")
            try convert(image,out,ext=="vhd" ? "vpc":"vhdx","raw",d.bytes)
            try stopCheck();try writeImage(out)
        } else if ["gz","bz2","zip","7z","xz","zst","zstd","lzma"].contains(ext){
            let out=temp.appendingPathComponent(image.deletingPathExtension().lastPathComponent)
            report("Decompressing disk image…",nil)
            let free=try temp.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
            try expand(image,out,min(d.bytes,Int64(free)-250000000));try stopCheck()
            try writeImage(out)
        } else {try writeImage(image)}
    } else if o.mode == .dos || o.mode == .msdos {
        guard d.block==512 else {throw Failure("FreeDOS requires 512-byte sectors.")}
        let url=temp.appendingPathComponent("FreeDOS.img")
        try dosPrefix(d.bytes,o).write(to:url)
        try d.check();try stopCheck()
        try capacityTest()
        // Remove stale GPT structures before installing the DOS MBR and filesystem.
        try run(diskutil,["eraseDisk","FAT32",o.label,"MBRFormat",d.id])
        try raw(d,url,report)
    } else {
        func format(_ installer:Installer?)throws {
            let reserve:Int64=o.gpt ? 400000000 : 67108864
            guard (installer?.needed ?? 0)+reserve<d.bytes else {throw Failure("Insufficient space. Choose a larger drive.")}
            let changes=try installer.map{try windowsChanges(o,$0,temp)} ?? [:]
            try d.check();try stopCheck()
            try capacityTest()
            if !o.quick {
                report("Zeroing USB…",nil)
                try run(diskutil,["zeroDisk",d.id]);try d.check();try stopCheck()
            }
            report("Formatting \(o.fs)…",nil)
            try run(diskutil,["eraseDisk",o.fs,o.label,o.gpt ? "GPTFormat" : "MBRFormat",d.id])
            try d.check()
            let list=try info(["list","-plist",d.id])
            let entries=(list["AllDisksAndPartitions"] as? [Info])?.first?["Partitions"] as? [Info]
            guard let id=entries?.last(where:{$0["VolumeName"] as? String==o.label})?["DeviceIdentifier"] as? String else {throw Failure("Formatted volume unavailable.")}
            let part=try disk(id)
            guard part["ParentWholeDisk"] as? String==d.id,let mount=part["MountPoint"] as? String,mount.hasPrefix("/Volumes/") else {throw Failure("Volume mount failed.")}
            let dest=URL(fileURLWithPath:mount)
            try installer?.copy(to:dest,report:report)
            try stopCheck()
            if o.icon {
                try asset("rufus.ico").write(to:dest.appendingPathComponent("RUFUS.ICO"))
                try o.autorun.write(to:dest.appendingPathComponent("AUTORUN.INF"))
            }
            for (path,u) in changes {
                let output=dest.appendingPathComponent(path)
                try fm.createDirectory(at:output.deletingLastPathComponent(),withIntermediateDirectories:true)
                if path=="sources/boot.wim" {
                    try d.check()
                    let partNow=try disk(id)
                    guard partNow["MountPoint"] as? String==mount,partNow["VolumeUUID"] as? String==part["VolumeUUID"] as? String else {throw Failure("Destination changed.")}
                    try fm.removeItem(at:output)
                }
                try run("/bin/cp",["-X",u.path,output.path])
                guard fm.contentsEqual(atPath:u.path,andPath:output.path) else {throw Failure("Setup file verification failed.")}
            }
            if installer != nil && o.validation {try installValidation(dest,report)}
        }
        if o.mode == .iso,let image {
            report("Inspecting Windows ISO…",nil)
            try mounted(image){root in try format(Installer(root))}
        } else {try format(nil)}
    }
    report("Ejecting…",nil);try d.check();try run(diskutil,["eject",d.id])
}

// Same bootloader naming and manifest convention as Rufus src/hash.c.
func installValidation(_ root:URL,_ report:Report)throws {
    report("Installing UEFI media validation…",nil)
    let base=root.appendingPathComponent("efi/boot")
    var changed=0
    for arch in ["x64","aa64","ia32"] {
        let name="boot"+arch+".efi",original=base.appendingPathComponent(name)
        guard fm.fileExists(atPath:original.path) else {continue}
        let saved=base.appendingPathComponent("boot"+arch+"_original.efi")
        let loader=try asset(name)
        try fm.moveItem(at:original,to:saved)
        do {try loader.write(to:original,options:.withoutOverwriting)}
        catch {try? fm.moveItem(at:saved,to:original);throw error}
        changed+=1
    }
    guard changed>0 else {throw Failure("No supported EFI loader was found.")}
    let prefix=root.path+"/"
    var manifest="",total=0
    guard let paths=fm.enumerator(at:root,includingPropertiesForKeys:[.isRegularFileKey],options:.skipsHiddenFiles) else {throw Failure("Cannot enumerate USB files.")}
    for case let url as URL in paths {
        let path=String(url.path.dropFirst(prefix.count))
        guard path.lowercased() != "md5sum.txt",try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true else {continue}
        let file=try FileHandle(forReadingFrom:url)
        var h=Insecure.MD5()
        while let block=try file.read(upToCount:4194304),!block.isEmpty {h.update(data:block);total+=block.count}
        try file.close()
        manifest+=h.finalize().map{String(format:"%02x",$0)}.joined()+"  ./"+path+"\n"
    }
    let header="# md5sum_totalbytes = 0x"+String(total,radix:16)+"\n"
    try Data((header+manifest).utf8).write(to:root.appendingPathComponent("md5sum.txt"))
}
