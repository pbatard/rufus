import Foundation
@main struct LinuxTest {
    static func main()throws {
        let tmp=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:false)
        defer {try? fm.removeItem(at:tmp)}
        let root=tmp.appendingPathComponent("iso/isolinux")
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        try Data("SERIAL 0 115200\r\nSAY RUFUS-MAC-SYSLINUX-OK\r\nPROMPT 1\r\n".utf8).write(to:root.appendingPathComponent("isolinux.cfg"))
        var o=Options();o.linux=true;o.bios=true;o.fs="FAT32";o.label="TEST"
        let img=try makeDisk(256*MiB,root.deletingLastPathComponent(),o,tmp){s,_ in print(s)}
        let p=Process(),log=tmp.appendingPathComponent("console")
        p.executableURL=URL(fileURLWithPath:tool("qemu-system-x86_64"))
        p.arguments=["-L",resources.path,"-display","none","-accel","tcg","-m","128","-nic","none","-monitor","none","-serial","file:"+log.path,"-boot","c","-drive","file="+img.path+",format=raw,if=ide,snapshot=on"]
        try p.run()
        var text=""
        for _ in 0..<80 where p.isRunning {
            Thread.sleep(forTimeInterval:0.1)
            text=(try? String(contentsOf:log,encoding:.isoLatin1)) ?? ""
            if text.contains("RUFUS-MAC-SYSLINUX-OK"){break}
        }
        if p.isRunning {p.terminate()};p.waitUntilExit()
        print(text.prefix(350))
        if !text.contains("RUFUS-MAC-SYSLINUX-OK"){exit(1)}
    }
}
