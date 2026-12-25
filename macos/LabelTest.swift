import Foundation
@main struct LabelTest {
 static func main() throws {
    let tmp=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:tmp,withIntermediateDirectories:false)
    defer {try? fm.removeItem(at:tmp)}
    func build(_ old:String,_ new:String,_ cfg:String,_ name:String="grub.cfg")throws->(String,String,Data) {
        let dir=tmp.appendingPathComponent(UUID().uuidString),root=dir.appendingPathComponent("iso")
        let boot=root.appendingPathComponent("EFI/BOOT")
        try fm.createDirectory(at:boot,withIntermediateDirectories:true)
        try Data("x".utf8).write(to:boot.appendingPathComponent("BOOTX64.EFI"))
        try Data(cfg.utf8).write(to:boot.appendingPathComponent(name))
        try Data("aa  ./EFI/BOOT/BOOTX64.EFI\nbb  ./EFI/BOOT/\(name)\n".utf8).write(to:root.appendingPathComponent("md5sum.txt"))
        // Read the label back from a real ISO, as the app does.
        let iso=dir.appendingPathComponent("test.iso")
        try run("/usr/bin/hdiutil",["makehybrid","-iso","-joliet","-default-volume-name",old,"-o",iso.path,root.path])
        // hdiutil strips spaces from ISO names, so store the exact label.
        try patch(iso,32808,Data(old.padding(toLength:32,withPad:" ",startingAt:0).utf8))
        precondition(isoLabel(iso)==old,isoLabel(iso) ?? "none")
        var o=Options();o.linux=true;o.label=new
        let work=dir.appendingPathComponent("work");try fm.createDirectory(at:work,withIntermediateDirectories:false)
        let img=try makeDisk(128*MiB,root,o,work,{_,_ in},isoLabel(iso))
        func read(_ path:String)throws->String {String(decoding:try run(tool("mtools"),["-c","mtype","-i",img.path+"@@1048576","::/"+path]),as:UTF8.self)}
        let b=try readAt(img,1048576,512)
        let data=le(b,14,2)+le(b,16,1)*le(b,36)
        return (try read("EFI/BOOT/"+name),try read("md5sum.txt"),try readAt(img,1048576+data*512,64))
    }
    var (cfg,sums,root)=try build("FEDORA_WS_43","LINUX","search --no-floppy --set=root -l 'FEDORA_WS_43'\n\tlinux /vmlinuz root=live:CDLABEL=FEDORA_WS_43 quiet\n\tlinux /x a=FEDORA_WS_43-2\nmenuentry 'FEDORA_WS_43' {\n")
    precondition(cfg=="search --no-floppy --set=root -l 'LINUX'\n\tlinux /vmlinuz root=live:CDLABEL=LINUX quiet\n\tlinux /x a=FEDORA_WS_43-2\nmenuentry 'FEDORA_WS_43' {\n",cfg)
    precondition(sums.contains("BOOTX64") && !sums.contains("grub.cfg"),sums)
    precondition(root[32..<43].elementsEqual("LINUX      ".utf8) && root[43]==8,"Volume label entry")
    (cfg,_,_)=try build("ARCH_202612","MY USB","options archisobasedir=arch archisolabel=ARCH_202612\n","arch.conf")
    precondition(cfg=="options archisobasedir=arch archisolabel=MY\\x20USB\n",cfg)
    (cfg,_,_)=try build("MY DISC","LINUX","linuxefi /v inst.stage2=hd:LABEL=MY\\x20DISC quiet\nsearch -l 'MY DISC'\n")
    precondition(cfg=="linuxefi /v inst.stage2=hd:LABEL=LINUX quiet\nsearch -l 'LINUX'\n",cfg)
    print("Label tests passed")
 }
}
