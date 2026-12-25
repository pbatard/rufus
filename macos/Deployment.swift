// GPL-3.0-or-later. The offline guest only sees private files, never host devices.
import Foundation
import Darwin

enum Deployment:String {
    case portable="Windows To Go", refs="ReFS", capture="Capture FFU", apply="Apply FFU"
}
extension Options {
    var deployment:Deployment? {
        if mode == .none && fs=="ReFS" {return .refs}
        if mode == .iso && portable {return .portable}
        if mode == .iso && ffu {return .apply}
        return nil
    }
}
let GiB=1024*MiB
func fileLength(_ u:URL)throws->Int64 {
    let values=try u.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
    guard values.isRegularFile==true,values.isSymbolicLink != true,let n=values.fileSize,n>0 else {throw Failure("A non-empty local file is required: "+u.lastPathComponent)}
    return Int64(n)
}
func isolatedLocation(_ url:URL,_ drive:Drive)throws {
    let u=url.resolvingSymlinksInPath()
    let v=try u.resourceValues(forKeys:[.volumeIsInternalKey,.volumeIsLocalKey,.volumeURLKey])
    if v.volumeIsInternal==true {return}
    guard v.volumeIsLocal==true,let vol=v.volume else {throw Failure("Choose a local volume separate from the selected USB.")}
    let meta=try disk(vol.path)
    var ids=[String]()
    if let store=meta["APFSPhysicalStores"] as? [Info] {
        ids=store.compactMap{$0["APFSPhysicalStore"] as? String ?? $0["DeviceIdentifier"] as? String}
    }
    if ids.isEmpty,let container=meta["APFSContainerReference"] as? String {
        let detail=try info(["apfs","list","-plist",container])
        let stores=(detail["Containers"] as? [Info])?.first?["PhysicalStores"] as? [Info]
        ids=stores?.compactMap{$0["DeviceIdentifier"] as? String} ?? []
    }
    if ids.isEmpty,let parent=meta["ParentWholeDisk"] as? String {ids=[parent]}
    guard !ids.isEmpty else {throw Failure("Cannot verify the volume’s physical disk.")}
    for id in ids {
        let part=try disk(id)
        guard let parent=part["ParentWholeDisk"] as? String,parent != drive.id,
              try disk(parent)["VirtualOrPhysical"] as? String=="Physical" else {throw Failure("The source, workspace and backup must be separate from the destination USB.")}
    }
}
func inputSize(_ url:URL)throws->Int64 {
    if ["iso","ffu"].contains(url.pathExtension.lowercased()) {return try fileLength(url)}
    return try imageSize(url)
}
func readAt(_ file:URL,_ offset:UInt64,_ length:Int)throws->Data {
    let h=try FileHandle(forReadingFrom:file);defer{try? h.close()}
    try h.seek(toOffset:offset)
    guard let bytes=try h.read(upToCount:length),bytes.count==length else {throw Failure("Short image read.")}
    return bytes
}
func le(_ d:Data,_ at:Int,_ size:Int=4)->UInt64 {
    var value:UInt64=0
    for i in 0..<size {value |= UInt64(d[at+i]) << (8*i)}
    return value
}
func requireFFU(_ url:URL)throws {
    let h=try readAt(url,0,32)
    guard h[4..<16].elementsEqual("SignedImage ".utf8),le(h,0)>=32,le(h,16)>0,le(h,16)<=16384,le(h,28)>0 else {throw Failure("Unsupported or incomplete FFU header.")}
}
func inspectOutput(_ url:URL,_ task:Deployment,_ gpt:Bool)throws {
    let length=try fileLength(url)
    let head=try readAt(url,0,1024)
    guard le(head,510,2)==0xaa55 else {throw Failure("Missing disk boot signature.")}
    let guid=head[512..<520].elementsEqual("EFI PART".utf8)
    guard guid == (task == .apply || task == .capture || gpt) else {throw Failure("Unexpected partition map. FFU requires GPT.")}
    var types=[String]()
    func record(_ sector:UInt64)throws {
        guard sector>0,sector<UInt64(length/512) else {throw Failure("Invalid partition offset.")}
        let b=try readAt(url,sector*512,512)
        if b[3..<7].elementsEqual("ReFS".utf8) {types.append("ReFS")}
        if b[3..<11].elementsEqual("NTFS    ".utf8) {types.append("NTFS")}
        if b[82..<87].elementsEqual("FAT32".utf8) {types.append("FAT32")}
    }
    if guid {
        let count=Int(le(head,592)),stride=Int(le(head,596)),start=le(head,584,8)
        guard count>0,count<=4096,stride==128,start>1,start<2048 else {throw Failure("Unsupported GPT geometry.")}
        let map=try readAt(url,start*512,count*stride)
        guard map.gptCRC==Int64(le(head,600)) else {throw Failure("GPT entry checksum failed.")}
        var header=Data(head[512..<604])
        header.putLE(16,0,4)
        guard le(head,524)==92,header.gptCRC==Int64(le(head,528)) else {throw Failure("GPT header checksum failed.")}
        var used=0
        for i in 0..<count where map[(i*128)..<(i*128+16)].contains(where:{$0 != 0}) {
            used+=1;try record(le(map,i*128+32,8))
        }
        guard used>0 else {throw Failure("No partitions in GPT.")}
    } else {
        for i in 0..<4 where head[450+16*i] != 0 {try record(le(head,454+16*i))}
    }
    if task == .portable && !(types.contains("NTFS") && types.contains("FAT32")) {throw Failure("Windows or system partition missing.")}
    if task == .refs && !types.contains("ReFS") {throw Failure("ReFS signature missing. No USB write was started.")}
}

struct GuestJob {
    let task:Deployment,options:Options,directory:URL
    let token=UUID().uuidString.replacingOccurrences(of:"-",with:"")
    var diskImage:URL {directory.appendingPathComponent("disk.raw")}
    var control:URL {directory.appendingPathComponent("exchange.raw")}
    var cd:URL {directory.appendingPathComponent("boot.iso")}
    var tag:String {"R"+String(token.prefix(7))+".ID"}
    var diskCommands:String {
        let label=options.label
        let unit=options.cluster==65536 ? "65536":"4096"
        var lines=["select disk 0","clean",options.gpt ? "convert gpt":"convert mbr"]
        if task == .refs {
            lines += ["create partition primary","format fs=refs unit=\(unit) quick label=\"\(label)\"","assign letter=W"]
        } else {
            lines += [options.gpt ? "create partition efi size=300":"create partition primary size=300"]
            if !options.gpt {lines.append("active")}
            lines += ["format fs=fat32 quick label=SYSTEM","assign letter=S"]
            if options.gpt {lines.append("create partition msr size=16")}
            lines += ["create partition primary","format fs=ntfs quick label=\"\(label)\"","assign letter=W"]
        }
        return (lines+["exit",""]).joined(separator:"\r\n")
    }
    var batch:String {
        var lines=[
            "@echo off","setlocal EnableExtensions DisableDelayedExpansion",
            "wpeinit","set \"R=\"",
            #"for %%i in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do if exist %%i:\TAGFILE set "R=%%i:""#.replacingOccurrences(of:"TAGFILE",with:tag),
            "if not defined R goto done",
            #"set "LOG=%R%\job.log""#,
            #"echo Starting deployment > "%LOG%""#,
            #"md "%R%\Scratch""#,
            #"set "TEMP=%R%\Scratch""#,
            #"set "TMP=%TEMP%""#
        ]
        func command(_ s:String){lines.append(s + #" >> "%LOG%" 2>&1"#);lines.append("if errorlevel 1 goto failed")}
        func required(_ path:String){lines.append("if not exist \""+path+"\" goto failed")}
        if task == .portable || task == .refs {
            command(#"diskpart /s X:\Windows\System32\RufusDisk.txt"#)
            required(#"W:\"#)
        }
        switch task {
        case .portable:
            lines.append("set \"OS=\"")
            for ext in ["wim","esd"] {
                lines.append(#"for %%i in (C D E F G H I J K L M N O P Q R S T U V Y Z) do if exist %%i:\sources\install.EXT set "OS=%%i:\sources\install.EXT""#.replacingOccurrences(of:"EXT",with:ext))
            }
            lines.append("if not defined OS goto failed")
            command(#"dism /English /ScratchDir:"%TEMP%" /Apply-Image /ImageFile:"%OS%" /Index:"# + String(options.edition) + #" /ApplyDir:W:\ /Verify"#)
            required(#"W:\Windows\System32\config\SYSTEM"#)
            command(#"dism /English /ScratchDir:"%TEMP%" /Image:W:\ /Apply-Unattend:X:\Windows\System32\RufusSAN.xml"#)
            command(#"reg load HKLM\RufusOS W:\Windows\System32\Config\SYSTEM"#)
            command(#"reg add HKLM\RufusOS\ControlSet001\Control /v PortableOperatingSystem /t REG_DWORD /d 1 /f"#)
            command(#"reg unload HKLM\RufusOS"#)
            lines.append(#"if not exist W:\Windows\Panther md W:\Windows\Panther"#)
            if options.hasAnswer {command(#"copy /Y X:\Windows\System32\RufusOOBE.xml W:\Windows\Panther\Unattend.xml"#)}
            lines.append(#"md S:\EFI\Microsoft\Boot"#)
            command(#"bcdboot W:\Windows /s S: /f "# + (options.gpt ? "UEFI":"ALL"))
            required(#"S:\EFI\Microsoft\Boot\BCD"#)
            lines.append(#"if not exist S:\EFI\Boot md S:\EFI\Boot"#)
            lines.append(#"if not exist S:\EFI\Boot\bootx64.efi copy /Y S:\EFI\Microsoft\Boot\bootmgfw.efi S:\EFI\Boot\bootx64.efi"#)
            required(#"S:\EFI\Boot\bootx64.efi"#)
            command(#"bcdedit /store S:\EFI\Microsoft\Boot\BCD /set {default} recoveryenabled no"#)
            if !options.gpt {required(#"S:\Boot\BCD"#);required(#"S:\bootmgr"#)}
        case .refs:
            command(#"fsutil fsinfo volumeinfo W:"#)
        case .capture:
            command(#"dism /English /ScratchDir:"%TEMP%" /Capture-FFU /ImageFile:"%R%\output.ffu" /CaptureDrive:\\.\PhysicalDrive0 /Name:"Rufus USB" /Description:"Captured from a staged USB image""#)
            required(#"%R%\output.ffu"#)
            command(#"dism /English /Get-ImageInfo /ImageFile:"%R%\output.ffu""#)
        case .apply:
            required(#"%R%\input.ffu"#)
            command(#"dism /English /ScratchDir:"%TEMP%" /Apply-FFU /ImageFile:"%R%\input.ffu" /ApplyDrive:\\.\PhysicalDrive0"#)
        }
        lines += [#"(echo TOKEN)> "%R%\success.txt""#.replacingOccurrences(of:"TOKEN",with:token),"goto done",":failed",#"echo Deployment failed >> "%LOG%""#,":done","wpeutil shutdown",""]
        return lines.joined(separator:"\r\n")
    }
    func preparePE(_ root:URL)throws {
        try options.validate()
        let iso=directory.appendingPathComponent("pe")
        let boot=iso.appendingPathComponent("boot")
        let sources=iso.appendingPathComponent("sources")
        let src=root.appendingPathComponent("sources/boot.wim")
        guard fm.fileExists(atPath:src.path) else {throw Failure("Choose an x64 Windows installer or WinPE ISO with sources/boot.wim.")}
        try requireSpace(directory,2*(try fileLength(src))+128*MiB)
        try fm.createDirectory(at:boot,withIntermediateDirectories:true)
        try fm.createDirectory(at:sources,withIntermediateDirectories:false)
        for name in ["bootmgr","boot/bcd","boot/boot.sdi","boot/etfsboot.com","boot/fonts","boot/resources"] {
            let source=root.appendingPathComponent(name)
            if name=="boot/fonts" || name=="boot/resources" {
                if !fm.fileExists(atPath:source.path){continue}
            } else {_=try fileLength(source)}
            try fm.copyItem(at:source,to:iso.appendingPathComponent(name))
        }
        let target=sources.appendingPathComponent("boot.wim")
        try fm.copyItem(at:src,to:target)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:target.path)
        let meta=String(decoding:try run(wim,["info",target.path]),as:UTF8.self)
        let index=Int(meta.components(separatedBy:"\n").first{$0.hasPrefix("Boot Index:")}?.dropFirst(11).trimmingCharacters(in:.whitespaces) ?? "") ?? 0
        guard index>0 else {throw Failure("The supplied boot.wim has no bootable Windows PE image.")}
        let details=String(decoding:try run(wim,["info",target.path,String(index)]),as:UTF8.self)
        guard details.lowercased().contains("x86_64") || details.lowercased().contains("amd64") || details.lowercased().contains("x64") else {throw Failure("An x64 Windows PE image is required.")}
        let list=String(decoding:try run(wim,["dir",target.path,String(index)]),as:UTF8.self).lowercased()
        let required=["wpeutil.exe","cmd.exe","diskpart.exe"]+(task == .refs ? ["urefs.dll","drivers/refs.sys"]:["dism.exe"])+(task == .portable ? ["bcdboot.exe","bcdedit.exe"]:[])
        for f in required where !list.contains("/windows/system32/"+f+"\n") {
            throw Failure("Missing "+f+" in Windows PE. Choose a compatible x64 deployment ISO for "+task.rawValue+".")
        }
        var files=["winpeshl.ini":Data("[LaunchApps]\r\n%SYSTEMROOT%\\System32\\cmd.exe, /d /c X:\\Windows\\System32\\RufusJob.cmd\r\n".utf8),"RufusJob.cmd":Data(batch.utf8),"RufusDisk.txt":Data(diskCommands.utf8)]
        if task == .portable {
            let san=#"<?xml version="1.0" encoding="utf-8"?><unattend xmlns="urn:schemas-microsoft-com:unattend"><settings pass="offlineServicing"><component name="Microsoft-Windows-PartitionManager" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"><SanPolicy>4</SanPolicy></component></settings></unattend>"#
            files["RufusSAN.xml"]=Data(san.utf8)
            if options.hasAnswer {var prefs=options;prefs.lab=false;if prefs.hasAnswer {files["RufusOOBE.xml"]=try prefs.answer("amd64")} else {files["RufusOOBE.xml"]=Data(san.utf8)}}
        }
        var commands=[String]()
        for (name,data) in files {
            let url=directory.appendingPathComponent(name)
            guard !url.path.contains("\""),!url.path.contains("\n") else {throw Failure("Unsupported staging path.")}
            try data.write(to:url)
            commands.append("add \""+url.path+"\" /Windows/System32/"+name)
        }
        try run(wim,["update",target.path,String(index),"--command="+commands.joined(separator:"\n")])
        for (name,data) in files {
            let check=try run(wim,["extract",target.path,String(index),"/Windows/System32/"+name,"--to-stdout","--quiet"])
            guard check==data else {throw Failure("PE startup verification failed for "+name)}
        }
        try buildCD(iso)
        try fm.removeItem(at:iso)
    }
    func buildCD(_ iso:URL)throws {
        let boot=iso.appendingPathComponent("boot/etfsboot.com")
        let size=try fileLength(boot)
        guard size>=512,size<=32768,size%512==0 else {throw Failure("Invalid BIOS boot file.")}
        try run("/usr/bin/hdiutil",["makehybrid","-o",cd.path,"-iso","-joliet","-no-emul-boot","-eltorito-boot",boot.path,iso.path])
        let desc=try readAt(cd,17*2048,80)
        guard desc[7..<30].elementsEqual("EL TORITO SPECIFICATION".utf8) else {throw Failure("Boot catalog missing.")}
        let at=le(desc,71)*2048
        let catalog=try readAt(cd,at,64)
        guard catalog[32]==0x88,catalog[33]==0,try readAt(cd,le(catalog,40)*2048,Int(size))==Data(contentsOf:boot) else {throw Failure("El Torito entry verification failed.")}
        var count=Data(count:2);count.putLE(0,size/512,2)
        try patch(cd,Int64(at)+38,count)
    }
    var transfer:URL {directory.appendingPathComponent("transfer.ntfs")}
    func prepareExchange(_ input:URL?,_ capacity:Int64)throws {
        let size:Int64=task == .capture ? capacity+2*GiB : (try input.map(fileLength) ?? 0)+GiB
        let bytes=(size/MiB+1)*MiB
        try sparse(transfer,bytes)
        try run(tool("mkntfs"),["-Q","-F","-L","RFEXCHANGE","-s","512","-p","2048","-H","255","-S","63",transfer.path])
        var files=Files()
        try files.put(tag,Data(token.utf8),directory)
        if let input {files.paths["input.ffu"]=input}
        try files.writeNT(transfer,directory)
        try sparse(control,bytes+2*MiB)
        try table(control,[Slice(file:transfer,start:2048,length:bytes/512,kind:7)],false,false)
        try insert(transfer,control,MiB)
        try fm.removeItem(at:transfer)
    }
    func unpackExchange()throws {
        let size=try fileLength(control)-2*MiB
        guard le(try readAt(control,0,512),454)==2048 else {throw Failure("Missing VM exchange partition. The image was not released.")}
        try sparse(transfer,size)
        try insert(control,transfer,0,skip:MiB,count:size)
    }
    func result()throws {
        try unpackExchange()
        let cat=tool("ntfscat")
        let text=(try? run(cat,["-q",transfer.path,"/success.txt"])) ?? Data()
        guard String(decoding:text,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)==token else {
            let log=(try? run(cat,["-q",transfer.path,"/job.log"])) ?? Data()
            let reason=log.isEmpty ? "The guest did not return a completion marker. Check that the ISO boots x64 Windows PE and includes the required deployment components." : String(decoding:log.suffix(640),as:UTF8.self)
            throw Failure(task.rawValue+" failed in Windows PE. "+reason)
        }
    }
    func exportFFU(_ out:URL)throws {
        let temp=directory.appendingPathComponent("backup.ffu")
        guard !fm.fileExists(atPath:out.path),fm.createFile(atPath:temp.path,contents:nil) else {throw Failure("Choose a new backup filename.")}
        let file=try FileHandle(forWritingTo:temp)
        let p=Process()
        p.executableURL=URL(fileURLWithPath:tool("ntfscat"))
        p.arguments=["-q",transfer.path,"/output.ffu"]
        p.standardOutput=file;p.standardError=FileHandle.nullDevice;p.standardInput=FileHandle.nullDevice
        try p.run();p.waitUntilExit();try file.close()
        guard p.terminationStatus==0 else {throw Failure("Couldn't export the captured FFU.")}
        try requireFFU(temp)
        try fm.moveItem(at:temp,to:out)
    }
    func arguments(_ source:URL?)throws->[String] {
        var args=["-L",resources.path,"-machine","pc,accel=tcg","-cpu","max","-smp","2","-m","3584","-display","none","-vga","std","-no-reboot","-no-user-config","-nodefaults","-monitor","none","-parallel","none","-serial","none","-nic","none","-boot","order=d,strict=on"]
        func attach(_ url:URL,_ index:Int,_ optical:Bool)throws {
            let path=url.resolvingSymlinksInPath()
            _=try fileLength(path)
            guard path.path.hasPrefix("/"),!path.path.hasPrefix("/dev/"),optical || path.deletingLastPathComponent().path==directory.resolvingSymlinksInPath().path else {throw Failure("Only private temporary raw images can be writable in the guest.")}
            let name=path.path.replacingOccurrences(of:",",with:",,")
            args+=["-drive","file="+name+",if=ide,index="+String(index)+",format=raw,media="+(optical ? "cdrom,readonly=on":"disk,werror=stop")]
        }
        try attach(diskImage,0,false);try attach(control,1,false);try attach(cd,2,true)
        if let source {try attach(source,3,true)}
        return args
    }
    func launch(_ source:URL?,_ report:Report)throws {
        let p=Process(),log=directory.appendingPathComponent("runtime.log")
        fm.createFile(atPath:log.path,contents:nil)
        let stream=try FileHandle(forWritingTo:log)
        defer {try? stream.close()}
        p.executableURL=URL(fileURLWithPath:tool("qemu-system-x86_64"));p.arguments=try arguments(source)
        p.standardInput=FileHandle.nullDevice;p.standardError=stream;p.standardOutput=stream
        report("Windows PE · "+task.rawValue+"…",nil)
        try p.run()
        let start=Date()
        var failure:String?
        while p.isRunning {
            Thread.sleep(forTimeInterval:0.5)
            if stopFlag.isCancelled {failure="Cancelled before writing to USB."}
            if Date().timeIntervalSince(start)>14400 {failure="Windows PE timed out. No image released."}
            if let free=try? directory.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity,free<256*1048576 {failure="Insufficient staging space."}
            if failure != nil {
                p.terminate()
                for _ in 0..<20 where p.isRunning {Thread.sleep(forTimeInterval:0.1)}
                if p.isRunning {_=kill(p.processIdentifier,SIGKILL)}
                break
            }
        }
        p.waitUntilExit()
        if let failure {throw Failure(failure)}
        guard p.terminationStatus==0 else {
            let reason=String(decoding:((try? Data(contentsOf:log)) ?? Data()).suffix(450),as:UTF8.self)
            throw Failure("Deployment VM stopped: "+reason)
        }
        try stopCheck()
        report("Checking Windows PE results…",nil)
        try result()
    }
}
func windowsEditions(_ iso:URL)throws->[(Int,String)] {
    try mounted(iso){root in
        let files=["install.wim","install.esd"].map{root.appendingPathComponent("sources/"+$0)}
        guard let u=files.first(where:{fm.fileExists(atPath:$0.path)}) else {throw Failure("Windows To Go requires an x64 installer ISO with install.wim or install.esd.")}
        let lines=String(decoding:try run(wim,["info",u.path]),as:UTF8.self).components(separatedBy:"\n")
        var result=[(Int,String)](),index=0
        for line in lines {
            if line.hasPrefix("Index:") {index=Int(line.dropFirst(6).trimmingCharacters(in:.whitespaces)) ?? 0}
            if line.hasPrefix("Name:"),index>0 {
                result.append((index,String(line.dropFirst(5)).trimmingCharacters(in:.whitespaces)));index=0
            }
        }
        guard !result.isEmpty else {throw Failure("No Windows editions found.")}
        return result
    }
}
func neededFor(_ task:Deployment,_ bytes:Int64,_ file:URL?)->Int64 {
    switch task {
    case .portable:return min(bytes,40*GiB)+3*GiB
    case .refs:return 2*GiB
    case .capture:return bytes*4+3*GiB
    case .apply:return bytes+2*((try? file.map(fileLength)) ?? 0)+3*GiB
    }
}
func deploy(_ d:Drive,_ task:Deployment,_ o:Options,_ source:URL?,_ tmp:URL,_ report:Report,_ output:URL?=nil)throws -> URL {
    try d.check()
    guard d.block==512,d.bytes<2*1024*GiB,d.bytes>=512*MiB else {throw Failure("Windows deployment needs a 512-byte sector drive between 512 MiB and 2 TiB.")}
    if task == .portable && d.bytes<32_000_000_000 {throw Failure("Use a USB SSD of 32 GB or larger for Windows To Go.")}
    if task == .refs && d.removable {throw Failure("ReFS needs fixed media. Use a USB hard disk or SSD.")}
    guard let pe=o.peISO else {throw Failure("A compatible x64 Windows installation or Windows PE ISO is required.")}
    for location in [tmp,pe,source].compactMap({$0}) {try isolatedLocation(location,d)}
    if task == .apply,let source {try requireFFU(source)}
    try requireSpace(tmp,neededFor(task,d.bytes,source))
    let job=GuestJob(task:task,options:o,directory:tmp)
    report("Preparing isolated Windows PE…",nil)
    try mounted(pe){try job.preparePE($0)}
    try stopCheck()
    if task == .capture {
        guard let output,!fm.fileExists(atPath:output.path) else {throw Failure("Choose a new FFU filename.")}
        try isolatedLocation(output.deletingLastPathComponent(),d)
        report("Reading a temporary copy of the USB…",nil)
        try backup(d,job.diskImage,external:true)
        try inspectOutput(job.diskImage,.capture,true)
    } else {
        try sparse(job.diskImage,d.bytes)
    }
    report("Preparing virtual exchange disk…",nil)
    try job.prepareExchange(task == .apply ? source:nil,d.bytes)
    try stopCheck()
    try job.launch(task == .portable ? source:nil,report)
    if task == .capture,let output {
        try job.exportFFU(output)
        return output
    }
    try inspectOutput(job.diskImage,task,o.gpt)
    try d.check()
    return job.diskImage
}
