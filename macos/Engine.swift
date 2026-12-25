import Foundation
import IOKit
import IOKit.storage

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text:String) { errorDescription = text }
}
let fm = FileManager.default
typealias Info = [String:Any]
typealias Report = (String, Double?) -> Void
func sizeText(_ n:Int64) -> String { ByteCountFormatter.string(fromByteCount:n,countStyle:.file) }

@discardableResult func run(_ command:String,_ args:[String]) throws -> Data {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath:command)
    process.arguments = args
    process.standardOutput = pipe
    process.standardError = pipe
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let result = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        let msg = String(decoding:result.suffix(700),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
        throw Failure(msg.isEmpty ? "\(command) stopped (\(process.terminationStatus))." : msg)
    }
    return result
}
let diskutil = "/usr/sbin/diskutil"
func info(_ args:[String]) throws -> Info {
    let data = try run(diskutil,args)
    guard let dict = try PropertyListSerialization.propertyList(from:data,format:nil) as? Info else {throw Failure("Cannot read disk metadata.")}
    return dict
}
func disk(_ id:String) throws -> Info { try info(["info","-plist",id]) }
func registryID(_ id:String) throws -> UInt64 {
    let service = IOServiceGetMatchingService(kIOMainPortDefault,IOBSDNameMatching(kIOMainPortDefault,0,id))
    guard service != 0 else {throw Failure("Drive disconnected.")}
    defer { IOObjectRelease(service) }
    var result:UInt64 = 0
    guard IORegistryEntryGetRegistryEntryID(service,&result) == 0, result != 0 else {throw Failure("Cannot identify drive.")}
    return result
}
struct Drive: Hashable, Identifiable {
    let removable:Bool
    let id:String, name:String, path:String, bytes:Int64, block:Int64, session:UInt64
    var title:String { "\(name) · \(sizeText(bytes)) · \(id)" }
    init(_ id:String,_ d:Info,_ session:UInt64,_ fixed:Bool=false) throws {
        guard id.range(of:"^disk[1-9][0-9]*$",options:.regularExpression) != nil,
              d["DeviceIdentifier"] as? String == id, d["Internal"] as? Bool == false,
              d["WholeDisk"] as? Bool == true, d["Writable"] as? Bool == true,
              let removable=d["Removable"] as? Bool, removable || fixed, d["BusProtocol"] as? String == "USB",
              d["VirtualOrPhysical"] as? String == "Physical",
              let name = d["MediaName"] as? String,let path = d["DeviceTreePath"] as? String,
              let bytes = d["TotalSize"] as? Int64,bytes > 0,
              let block = d["DeviceBlockSize"] as? Int64,[512,4096].contains(block)
        else {throw Failure("Only writable, removable external USB disks are allowed.")}
        self.removable=removable; self.id=id; self.name=name; self.path=path; self.bytes=bytes; self.block=block; self.session=session
    }
    static func load(_ id:String,_ fixed:Bool=false) throws -> Drive {try Drive(id,disk(id),registryID(id),fixed)}
    static func list(_ fixed:Bool=false) throws -> [Drive] {
        let list = try info(["list","-plist","external","physical"])
        return (list["WholeDisks"] as? [String] ?? []).compactMap {try? load($0,fixed)}
    }
    func check() throws {
        guard try Drive.load(id,!removable) == self else {throw Failure("The USB drive changed. Refresh and select it again.")}
    }
}
func imageSize(_ url:URL) throws -> Int64 {
    let values = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.volumeIsInternalKey])
    guard values.isRegularFile == true,values.volumeIsInternal == true,let n = values.fileSize,n > 0 else {throw Failure("Choose a nonempty image saved on your Mac’s internal disk.")}
    return Int64(n)
}
func quoted(_ s:String) -> String { "'" + s.replacingOccurrences(of:"'",with:"'\\''") + "'" }
func rawScript(_ drive:Drive,_ url:URL,_ n:Int64,operation:String) -> String {
    // Only fixed system tools run with elevated privileges. Recheck after authentication.
    let script = """
    set -eu
    d=\(drive.id)
    check() {
        p=$(/usr/sbin/diskutil info -plist "$d")
        field() { printf '%s' "$p" | /usr/bin/plutil -extract "$1" raw -o - -; }
        [ "$(field Internal)" = false ] && [ "$(field WholeDisk)" = true ] &&
        [ "$(field Removable)" = \(drive.removable) ] && [ "$(field BusProtocol)" = USB ] &&
        [ "$(field VirtualOrPhysical)" = Physical ] && [ "$(field Writable)" = true ] &&
        [ "$(field DeviceTreePath)" = \(quoted(drive.path)) ] &&
        [ "$(field MediaName)" = \(quoted(drive.name)) ] &&
        [ "$(field TotalSize)" = \(drive.bytes) ] &&
        /usr/sbin/ioreg -r -c IOMedia -l -w 0 | /usr/bin/awk '/<class .*id 0x/{ok=index($0,"id 0x\(String(drive.session,radix:16)),")>0} /"BSD Name" = "\(drive.id)"/ && ok {found=1} END{exit !found}' || { echo 'Drive changed. Stopped.' >&2; exit 1; }
    }
    src=\(quoted(url.path))
    check
    /usr/sbin/diskutil unmountDisk "$d"
    check
    """
    return "/bin/bash -c " + quoted(script + "\n" + operation)
}
// Progress leaves the privileged script through a process running as the signed-in user,
// so nothing is ever created or opened for writing as root. Cancelling is an existence check.
func writer(_ n:Int64,_ progress:URL,_ cancel:URL) -> String {
    """
    exec 4> >(/usr/bin/sudo -u '#\(getuid())' /bin/bash -c '/bin/cat > "$1"' save \(quoted(progress.path)))
    watch() {
        while kill -0 "$1" 2>/dev/null; do
            if [ -e \(quoted(cancel.path)) ]; then
                kill "$1" 2>/dev/null || true
                wait "$1" 2>/dev/null || true
                echo 'Cancelled.' >&2
                exit 1
            fi
            /bin/sleep 0.3
        done
        wait "$1"
    }
    [ -f "$src" ] && [ "$(/usr/bin/stat -f %z "$src")" = \(n) ] || { echo 'The image changed. Stopped.' >&2; exit 1; }
    exec 3<>"/dev/r$d"
    check
    echo '@write' >&4
    /bin/dd if="$src" bs=4m status=progress >&3 2>&4 &
    watch $! || { echo 'Writing the image failed.' >&2; exit 1; }
    exec 3>&-
    /bin/sync
    check
    echo '@verify' >&4
    /bin/dd if="$src" bs=4m status=progress 2>&4 | /usr/bin/cmp -n \(n) - "/dev/$d" &
    watch $! || { echo 'Read-back verification failed.' >&2; exit 1; }
    """
}
// dd separates updates with carriage returns. Returns the current stage, bytes done, and any other message.
func parseProgress(_ data:Data) -> (verifying:Bool,bytes:Int64,note:String)? {
    let lines=String(decoding:data,as:UTF8.self).split(whereSeparator:{$0.isNewline}).map{$0.trimmingCharacters(in:.whitespaces)}
    guard let start=lines.lastIndex(where:{$0.hasPrefix("@")}) else {return nil}
    var bytes:Int64=0,note=""
    for line in lines[(start+1)...] {
        if line.contains(" bytes"),line.contains("transferred"),let n=Int64(line.prefix{$0.isNumber}) {bytes=n}
        else if line.hasPrefix("dd:") {note=line}
    }
    return (lines[start]=="@verify",bytes,note)
}
func writeVerified(_ drive:Drive,_ url:URL,_ n:Int64,_ report:Report,_ start:(String)throws->Process={try elevated($0)}) throws {
    let dir=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    defer {try? fm.removeItem(at:dir)}
    let progress=dir.appendingPathComponent("progress"),cancel=dir.appendingPathComponent("cancel"),errors=dir.appendingPathComponent("errors")
    report("Authorizing…",nil)
    let p=try start(rawScript(drive,url,n,operation:writer(n,progress,cancel)))
    fm.createFile(atPath:errors.path,contents:nil)
    let log=try FileHandle(forWritingTo:errors)
    defer {try? log.close()}
    p.standardOutput=log;p.standardError=log;p.standardInput=FileHandle.nullDevice
    try p.run()
    var note=""
    while p.isRunning {
        Thread.sleep(forTimeInterval:0.4)
        if stopFlag.isCancelled {
            if !fm.fileExists(atPath:cancel.path) {fm.createFile(atPath:cancel.path,contents:nil)}
        } else if let now=(try? Data(contentsOf:progress)).flatMap(parseProgress) {
            note=now.note
            report((now.verifying ? "Verifying image":"Writing image")+" · "+sizeText(n),min(1,Double(now.bytes)/Double(n)))
        }
    }
    p.waitUntilExit()
    // A cancel that arrives after verification finished leaves a complete drive.
    if p.terminationStatus==0 {return}
    try stopCheck()
    if let last=(try? Data(contentsOf:progress)).flatMap(parseProgress),!last.note.isEmpty {note=last.note}
    let message=String(decoding:((try? Data(contentsOf:errors)) ?? Data()).suffix(700),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
    throw Failure([message.isEmpty ? "Writing stopped (\(p.terminationStatus)).":message,note].filter{!$0.isEmpty}.joined(separator:"\n"))
}
func checkRaw(_ drive:Drive,_ url:URL) throws {
    let n = try inputSize(url)
    guard n <= drive.bytes,n % drive.block == 0,n >= 512 else {throw Failure("Image must fit the USB drive and contain complete disk sectors.")}
    let f = try FileHandle(forReadingFrom:url)
    defer {try? f.close()}
    let sector = try f.read(upToCount:512) ?? Data()
    if url.pathExtension.lowercased()=="iso" && sector.suffix(2) != Data([0x55,0xaa]) {throw Failure("This ISO lacks a hybrid boot sector. For Windows, choose Windows UEFI.")}
    try drive.check()
}
func raw(_ drive:Drive,_ url:URL,_ report:Report) throws {
    try checkRaw(drive,url)
    try writeVerified(drive,url,inputSize(url),report)
}
func elevated(_ command:String) throws -> Process {
    let p=Process()
    p.executableURL=URL(fileURLWithPath:"/usr/bin/osascript")
    p.arguments=["-e",elevation,command]
    return p
}
let elevation = "on run argv\nwith timeout of 86400 seconds\ndo shell script (item 1 of argv) with administrator privileges\nend timeout\nend run"
func authorize(_ command:String) throws {
    try run("/usr/bin/osascript",["-e",elevation,command])
}

let wim = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("wimlib-imagex").path
struct Installer {
    let root:URL
    var files = [(String,Int64)]()
    var needed:Int64 = 0
    init(_ root:URL,ntfs:Bool=false) throws {
        self.root=root
        var paths=Set<String>()
        func scan(_ folder:URL,_ prefix:String) throws {
            for u in try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) {
                let part=u.lastPathComponent, path=prefix+part
                guard !part.contains(where:{"\\:*?\"<>|".contains($0)}), paths.insert(path.lowercased()).inserted else {throw Failure("Unsupported FAT32 path \(path)")}
                let a=try u.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey,.fileSizeKey])
                guard a.isSymbolicLink != true else {throw Failure("Unexpected shortcut in ISO.")}
                if a.isDirectory == true {try scan(u,path+"/");continue}
                guard a.isRegularFile == true, let length=a.fileSize else {throw Failure("Cannot read \(path)")}
                let n=Int64(length)
                guard ntfs || n < 4294967296 || path.lowercased()=="sources/install.wim" else {throw Failure("\(path) exceeds FAT32’s file limit. Choose an ISO with install.wim.")}
                files.append((path,n)); needed += ((n+32767)/32768)*32768
            }
        }
        try scan(root,"")
        let names=Set(files.filter{$0.1>0}.map{$0.0.lowercased()})
        guard names.contains("sources/boot.wim"),
              !names.isDisjoint(with:["sources/install.wim","sources/install.esd","sources/install.swm"]),
              !names.isDisjoint(with:["efi/boot/bootx64.efi","efi/boot/bootaa64.efi","efi/boot/bootia32.efi"])
        else {throw Failure("No Windows UEFI installer found. Choose a Windows installation ISO.")}
        if !ntfs && files.contains(where:{$0.1 >= 4294967296}) {try run(wim,["info",root.appendingPathComponent(files.first{$0.1 >= 4294967296}!.0).path])}
    }
    func copy(to dest:URL,splitAt:Int64=4294967296,partSize:Int=3800,report:Report) throws {
        var count:Int64=0
        let total=files.reduce(Int64(0)){$0+$1.1}
        var swm:URL?
        for (path,n) in files {
            try stopCheck()
            let a=root.appendingPathComponent(path),b=dest.appendingPathComponent(path)
            let parent=b.deletingLastPathComponent()
            try fm.createDirectory(at:parent,withIntermediateDirectories:true)
            if n>=splitAt && path.lowercased()=="sources/install.wim" {
                let out=parent.appendingPathComponent("install.swm")
                report("Splitting install.wim for FAT32…",nil)
                try run(wim,["split",a.path,out.path,String(partSize)])
                swm=out
            } else {
                let input=try FileHandle(forReadingFrom:a)
                guard fm.createFile(atPath:b.path,contents:nil) else {throw Failure("Cannot create \(path)")}
                let output=try FileHandle(forWritingTo:b)
                var bytes:Int64=0
                while let chunk=try input.read(upToCount:4*1024*1024),!chunk.isEmpty {
                    try stopCheck();try output.write(contentsOf:chunk); bytes+=Int64(chunk.count)
                    if n>16000000 {report("Copying \(a.lastPathComponent)",Double(count+bytes)/Double(total))}
                }
                try input.close();try output.close()
                guard bytes==n else {throw Failure("Incomplete file \(path)")}
            }
            count+=n
            report("Copying Windows files",Double(count)/Double(total))
        }
        sync()
        report("Verifying USB contents…",nil)
        for (path,n) in files {
            if n>=splitAt && path.lowercased()=="sources/install.wim" {continue}
            guard fm.contentsEqual(atPath:root.appendingPathComponent(path).path,andPath:dest.appendingPathComponent(path).path) else {throw Failure("Verification failed for \(path).")}
        }
        if let swm {
            report("Checking split Windows image…",nil)
            try run(wim,["verify",swm.path,"--ref="+swm.deletingLastPathComponent().path+"/install*.swm"])
        }
    }
}
func mounted<T>(_ image:URL,_ body:(URL)throws->T) throws -> T {
    let dir=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:false)
    defer { _=rmdir(dir.path) }
    try run("/usr/bin/hdiutil",["attach","-readonly","-nobrowse","-mountpoint",dir.path,image.path])
    defer { _=try? run("/usr/bin/hdiutil",["detach",dir.path]) }
    return try body(dir)
}
