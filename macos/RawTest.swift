import Foundation
@main struct RawTest {
 static func main() throws {
    let source=URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent("sample.iso")
    let dest=source.deletingLastPathComponent().appendingPathComponent("raw-test.img")
    let n=try imageSize(source)
    let fake=try Drive("disk99999",["MediaName":"Dummy","DeviceTreePath":"Test","DeviceIdentifier":"disk99999","Internal":false,"Removable":true,"WholeDisk":true,"Writable":true,"BusProtocol":"USB","VirtualOrPhysical":"Physical","TotalSize":Int64(8000000),"DeviceBlockSize":Int64(512)],1)
    let script=rawScript(fake,source,n).replacingOccurrences(of:"'\\''",with:"'")
    let body=String(script.components(separatedBy:"/usr/sbin/diskutil unmountDisk \"$d\"")[1].dropLast())
    let test="set -eu\ncheck(){ true; }\nsrc="+quoted(source.path)+"\n"+body.replacingOccurrences(of:"\"/dev/r$d\"",with:quoted(dest.path)).replacingOccurrences(of:"\"/dev/$d\"",with:quoted(dest.path))
    precondition(!test.contains("/dev/"))
    try run("/bin/bash",["-c",test])
    precondition(fm.contentsEqual(atPath:source.path,andPath:dest.path))
    print("Raw copy and verification passed")
 }
}
