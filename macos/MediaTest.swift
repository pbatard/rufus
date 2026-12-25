import Foundation
@main struct MediaTest {
 static func main(){
    do {try tests()}catch{print("FAIL",error.localizedDescription);exit(1)}
 }
 static func tests()throws {
    let base=URL(fileURLWithPath:fm.currentDirectoryPath)
    let dir=base.appendingPathComponent("test-"+UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:false)
    print(dir.path)
    let sample=dir.appendingPathComponent("sample")
    try fm.copyItem(at:base.appendingPathComponent("sample"),to:sample)
    try fm.removeItem(at:sample.appendingPathComponent("sources/boot.wim"))
    try fm.copyItem(at:sample.appendingPathComponent("sources/install.wim"),to:sample.appendingPathComponent("sources/boot.wim"))
    try Data("bios".utf8).write(to:sample.appendingPathComponent("bootmgr"))
    let linux=dir.appendingPathComponent("liveISO")
    try fm.createDirectory(at:linux.appendingPathComponent("live"),withIntermediateDirectories:true)
    try fm.copyItem(at:sample.appendingPathComponent("efi"),to:linux.appendingPathComponent("efi"))
    try Data("linux /live/vmlinuz boot=live ---".utf8).write(to:linux.appendingPathComponent("grub.cfg"))
    for mode in ["winnt","winfat","linux","ext2","ext3","ext4","UDF","NTFS"] {
        let sub=dir.appendingPathComponent(mode)
        try fm.createDirectory(at:sub,withIntermediateDirectories:false)
        var o=Options();o.label="TEST";o.mode = .none;o.fs=mode
        var root:URL?
        if mode.hasPrefix("win") {
            o.mode = .iso;o.windows=true;o.lab=true;o.offline=true;o.privacy=true;o.validation=true
            o.bios=mode=="winfat";o.gpt = !o.bios;o.fs=o.bios ? "FAT32":"NTFS";root=sample
            let xml=try o.answer("amd64")
            precondition(XMLParser(data:xml).parse())
        }
        if mode=="linux" {o.mode = .iso;o.fs="FAT32";o.linux=true;o.persist=true;root=linux}
        print(mode)
        let out=try makeDisk(384*MiB,root,o,sub){s,_ in print(s)}
        let n=try imageSize(out);precondition(n==384*MiB)
        if mode=="linux" {
            let result=try run(tool("mtools"),["-c","mtype","-i",out.path+"@@1048576","::/grub.cfg"])
            precondition(String(decoding:result,as:UTF8.self).contains(" persistence "))
        }
    }
    for format in ["vpc","vhdx"] {
        let v=dir.appendingPathComponent(format)
        try convert(base.appendingPathComponent("sample.iso"),v,"raw",format,512*MiB)
        try convert(v,dir.appendingPathComponent(format+".raw"),format,"raw",512*MiB)
        print(format,"OK")
    }
    print("Media tests passed")
 }
}
