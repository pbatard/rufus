import Foundation
@main struct MoreTests {
 static func main()throws {
    let base=URL(fileURLWithPath:fm.currentDirectoryPath)
    let dir=base.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:false)
    defer{try? fm.removeItem(at:dir)}
    let test=dir.appendingPathComponent("capacity.img")
    let command=testPattern(1048576).replacingOccurrences(of:"\"/dev/r$d\"",with:quoted(test.path))
    precondition(!command.contains("/dev/r$d"))
    try run("/bin/bash",["-c","set -eu\ncheck(){ true; }\n"+command])
    let size=try imageSize(test)
    precondition(size==1048576)
    for ext in ["xz","zst","bz2","gz","lzma"] {
        let src=dir.appendingPathComponent("file."+ext),out=dir.appendingPathComponent("out."+ext)
        let cmd=["xz":"/opt/homebrew/bin/xz","lzma":"/opt/homebrew/bin/xz","zst":"/opt/homebrew/bin/zstd","bz2":"/usr/bin/bzip2","gz":"/usr/bin/gzip"][ext]!
        try run(cmd,(ext=="lzma" ? ["--format=lzma"]:[])+["-c",test.path]).write(to:src)
        try expand(src,out,1048576)
        precondition(fm.contentsEqual(atPath:test.path,andPath:out.path))
        print(ext,"passed")
    }
    for i in 0...15 {
        var o=Options()
        o.lab=i&1==1;o.privacy=i&2==2;o.offline=i&4==4;o.regional=i&8==8
        let xml=try o.answer("amd64")
        precondition(XMLParser(data:xml).parse())
    }
    var o=Options();o.mode = .msdos;o.legacy=true;o.dosSource=dir;o.label="MSDOS"
    for name in ["IO.SYS","COMMAND.COM","MSDOS.SYS"] {try Data(name.utf8).write(to:dir.appendingPathComponent(name))}
    let dos=dir.appendingPathComponent("msdos.img")
    try dosPrefix(1024*MiB,o).write(to:dos)
    let f=try FileHandle(forWritingTo:dos);try f.truncate(atOffset:1073741824);try f.close()
    let output=try run(tool("mtools"),["-c","mtype","-i",dos.path+"@@32256","::/io.sys"])
    precondition(String(decoding:output,as:UTF8.self)=="IO.SYS")
    print("All checks passed")
 }
}
