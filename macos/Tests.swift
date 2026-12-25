import Foundation
@main struct Tests {
 static func main() throws {
    let base=URL(fileURLWithPath:fm.currentDirectoryPath)
    let iso=base.appendingPathComponent("sample.iso")
    print(try imageSize(iso))
    if CommandLine.arguments.contains("--devices") {
        for drive in try Drive.list() {
            print(drive.title)
            var bad=try disk(drive.id)
            for key in ["Internal","Removable","WholeDisk","Writable"] {
                var test=bad;test[key] = !(bad[key] as! Bool)
                precondition((try? Drive(drive.id,test,drive.session)) == nil)
            }
            bad["BusProtocol"]="PCI"
            precondition((try? Drive(drive.id,bad,drive.session)) == nil)
            let script=rawScript(drive,iso,512,operation:writer(512,base.appendingPathComponent("p"),base.appendingPathComponent("c")))
            try run("/bin/bash",["-n","-c",script])
            let readOnly=String(script.components(separatedBy:"/usr/sbin/diskutil unmountDisk")[0])+"exit 0'"
            try run("/bin/bash",["-c",readOnly])
            print("Read-only drive checks passed")
        }
    }
    func test(_ source:URL)throws {
        let i=try Installer(source)
        for split in [true,false] {
            let dir=URL(fileURLWithPath:ProcessInfo.processInfo.environment["DEST"] ?? base.path).appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at:dir,withIntermediateDirectories:false)
            defer {try? fm.removeItem(at:dir)}
            try i.copy(to:dir,splitAt:split ? 1000000 : 4294967296,partSize:1){s,_ in print(s)}
            try installValidation(dir){s,_ in print(s)}
            let sums=try String(contentsOf:dir.appendingPathComponent("md5sum.txt"),encoding:.utf8)
            precondition(sums.lowercased().contains("./efi/boot/bootx64_original.efi"))
            precondition(fm.contentsEqual(atPath:source.appendingPathComponent("efi/boot/bootx64.efi").path,andPath:dir.appendingPathComponent("efi/boot/bootx64_original.efi").path))
            if split { precondition(fm.fileExists(atPath:dir.appendingPathComponent("sources/install2.swm").path)) }
        }
    }
    if CommandLine.arguments.contains("--devices") {try mounted(iso,test)} else {try test(base.appendingPathComponent("sample"))}
    print("Passed")
 }
}
