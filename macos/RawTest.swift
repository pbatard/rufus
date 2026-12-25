import Foundation
// Runs the real write, verify and cancel script against a private virtual disk. No administrator rights or USB.
@main struct RawTest {
 static func main() throws {
    let samples="@write\n     4194304 bytes (4194 kB, 4096 KiB) transferred 1.021s, 4108 kB/s\r"
    precondition(parseProgress(Data())==nil)
    precondition(parseProgress(Data(samples.utf8))! == (false,4194304,""))
    precondition(parseProgress(Data((samples+"\n@verify\n").utf8))! == (true,0,""))
    precondition(parseProgress(Data((samples+"\ndd: stdout: Input/output error\n").utf8))!.note.contains("Input/output"))

    let dir=URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent("raw-"+UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:false)
    defer {try? fm.removeItem(at:dir)}
    let source=dir.appendingPathComponent("source.iso"),backing=dir.appendingPathComponent("disk.img")
    let size=64*MiB
    try run("/bin/bash",["-c","/usr/bin/head -c \(size) /dev/urandom > "+quoted(source.path)])
    try sparse(backing,size)
    let attached=String(decoding:try run("/usr/bin/hdiutil",["attach","-nomount","-imagekey","diskimage-class=CRawDiskImage",backing.path]),as:UTF8.self)
    let id=String(attached.split(whereSeparator:{$0.isWhitespace}).first{$0.hasPrefix("/dev/disk")}!.dropFirst(5))
    defer {_=try? run("/usr/bin/hdiutil",["detach","/dev/"+id])}
    let meta=try disk(id)
    precondition(meta["VirtualOrPhysical"] as? String=="Virtual" && meta["TotalSize"] as? Int64==size)
    let fake=try Drive(id,["MediaName":"Dummy","DeviceTreePath":"Test","DeviceIdentifier":id,"Internal":false,"Removable":true,"WholeDisk":true,"Writable":true,"BusProtocol":"USB","VirtualOrPhysical":"Physical","TotalSize":size,"DeviceBlockSize":Int64(512)],1)
    func start(_ change:@escaping(String)->String)->(String)throws->Process {
        {command in
            let script=String(command.dropFirst("/bin/bash -c '".count).dropLast()).replacingOccurrences(of:"'\\''",with:"'")
            try run("/bin/bash",["-n","-c",script])
            let body=script.components(separatedBy:"/usr/sbin/diskutil unmountDisk \"$d\"")[1]
            let sudo="/usr/bin/sudo -u '#\(getuid())' "
            precondition(body.contains(sudo))
            let test="set -eu\nd=\(id)\ncheck(){ true; }\nsrc="+quoted(source.path)+"\n"+change(body.replacingOccurrences(of:sudo,with:""))
            let p=Process();p.executableURL=URL(fileURLWithPath:"/usr/bin/osascript")
            p.arguments=["-e",elevation.replacingOccurrences(of:" with administrator privileges",with:""),"/bin/bash -c "+quoted(test)]
            return p
        }
    }
    func same()throws->Bool {
        (try? run("/usr/bin/cmp",["-n",String(size),source.path,"/dev/"+id])) != nil
    }
    var seen=[String]()
    try writeVerified(fake,source,size,{s,_ in if seen.last != s {seen.append(s)}},start{$0})
    let ok=try same();precondition(ok);print("Write and verify passed",seen)

    // An ISO on a volume that is not internal must reach the drive check, not be refused for its location.
    let dmg=dir.appendingPathComponent("external.dmg"),mount=dir.appendingPathComponent("mount")
    try run("/usr/bin/hdiutil",["create","-size","8m","-fs","HFS+","-volname","EXTERNALTEST",dmg.path])
    try fm.createDirectory(at:mount,withIntermediateDirectories:false)
    try run("/usr/bin/hdiutil",["attach","-nobrowse","-mountpoint",mount.path,dmg.path])
    defer {_=try? run("/usr/bin/hdiutil",["detach",mount.path])}
    var hybrid=Data(count:1048576);hybrid.putLE(510,0xaa55,2)
    let external=mount.appendingPathComponent("hybrid.iso");try hybrid.write(to:external)
    precondition((try? imageSize(external))==nil,"The test volume should count as external")
    var refusal=""
    do {try checkRaw(fake,external)}catch{refusal=error.localizedDescription}
    precondition(refusal=="Only writable, removable external USB disks are allowed.",refusal)
    print("External ISO passed")

    // The write blocks forever on a full pipe, so only a working cancel can end it.
    let fifo=dir.appendingPathComponent("pipe")
    try run("/usr/bin/mkfifo",[fifo.path])
    let stuck=start{$0.replacingOccurrences(of:"exec 3<>\"/dev/r$d\"",with:"exec 3<>"+quoted(fifo.path))}
    DispatchQueue.global().asyncAfter(deadline:.now()+2){stopFlag.cancel()}
    let began=Date();var text=""
    do {try writeVerified(fake,source,size,{_,_ in},stuck)}catch{text=error.localizedDescription}
    precondition(text.hasPrefix("Cancelled") && Date().timeIntervalSince(began)<15,text)
    stopFlag=Progress(totalUnitCount:1);print("Cancel passed")

    // Damage one byte between writing and reading back.
    let damaged=start{$0.replacingOccurrences(of:"echo '@verify' >&4",with:"/usr/bin/head -c 4096 /dev/zero | /bin/dd of=/dev/r$d bs=4096 seek=9 2>&4\necho '@verify' >&4")}
    text=""
    do {try writeVerified(fake,source,size,{_,_ in},damaged)}catch{text=error.localizedDescription}
    precondition(text.contains("Read-back verification failed"),text);print("Damage detection passed")
 }
}
