import Foundation
@main struct Check {
 static func main() throws {
    var o=Options();o.mode = .dos;o.label="FREEDOS"
    let size:Int64=1024*1024*1024
    let data=try dosPrefix(size,o)
    let dest=URL(fileURLWithPath:"dos.img")
    try data.write(to:dest)
    let f=try FileHandle(forWritingTo:dest)
    try f.truncate(atOffset:UInt64(size));try f.close()
    let source=URL(fileURLWithPath:"abc")
    try Data("abc".utf8).write(to:source)
    let hashes=try digest(source){_,_ in}
    precondition(hashes.contains("900150983cd24fb0d6963f7d28e17f72") && hashes.contains("ba7816bf8f01cfea414140de5dae2223"))
    let gz=URL(fileURLWithPath:"abc.gz"),out=URL(fileURLWithPath:"abc-out")
    try run("/usr/bin/gzip",["-c",source.path]).write(to:gz)
    try expand(gz,out,100)
    precondition(fm.contentsEqual(atPath:source.path,andPath:out.path))
    print("Checks passed",data.count)
 }
}
