import Foundation
@main struct DeploymentTest {
 static func main(){
    do {try test()}catch {print("Failure:",error.localizedDescription);exit(1)}
 }
 static func test()throws {
    let tmp=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:tmp,withIntermediateDirectories:false)
    defer {try? fm.removeItem(at:tmp)}
    let source=tmp.appendingPathComponent("stub"),files=tmp.appendingPathComponent("src/Windows/System32")
    for dir in [source.appendingPathComponent("sources"),source.appendingPathComponent("boot"),files.appendingPathComponent("drivers")] {try fm.createDirectory(at:dir,withIntermediateDirectories:true)}
    for path in ["boot/boot.sdi","boot/bcd","bootmgr"] {try Data("stub".utf8).write(to:source.appendingPathComponent(path))}
    for path in ["wpeutil.exe","cmd.exe","diskpart.exe","drivers/refs.sys","urefs.dll","dism.exe","bcdedit.exe","bcdboot.exe"] {try Data("fixture".utf8).write(to:files.appendingPathComponent(path))}
    var code=Data(count:4096)
    code.replaceSubrange(0..<3,with:[0xe9,0xfd,0x07])
    code.replaceSubrange(2048..<2055,with:[0xba,0xf4,0,0xb0,0x2a,0xee,0xf4])
    try code.write(to:source.appendingPathComponent("boot/etfsboot.com"))
    let boot=source.appendingPathComponent("sources/boot.wim")
    try run(wim,["capture",tmp.appendingPathComponent("src").path,boot.path,"Fixture","--boot"])
    try run(wim,["info",boot.path,"1","--image-property","WINDOWS/ARCH=9"])
    let before=try Data(contentsOf:boot)
    for task:Deployment in [.portable,.capture,.apply,.refs] {
        var o=Options();o.portable=task == .portable;o.gpt=true;o.windows=o.portable;o.edition=2
        let dir=tmp.appendingPathComponent(task.rawValue)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        let job=GuestJob(task:task,options:o,directory:dir)
        try job.preparePE(source)
        let after=try Data(contentsOf:boot)
        precondition(before==after)
        try sparse(job.diskImage,128*MiB)
        try job.prepareExchange(nil,128*MiB)
        let arguments=try job.arguments(nil)
        precondition(!arguments.contains(where:{$0.contains("/dev/")}))
        precondition(arguments.contains("-nic") && arguments.contains("-nodefaults"))
        precondition(job.batch.contains(job.tag) && job.batch.contains(job.token))
        if task == .portable {
            precondition(job.batch.contains("/Index:2") && job.diskCommands.contains("partition efi"))
            let p=Process()
            p.executableURL=URL(fileURLWithPath:tool("qemu-system-x86_64"))
            p.arguments=arguments.map{$0=="3584" ? "256":$0}+["-device","isa-debug-exit,iobase=0xf4,iosize=4"]
            try p.run()
            for _ in 0..<150 where p.isRunning {Thread.sleep(forTimeInterval:0.1)}
            if p.isRunning {p.terminate()}
            p.waitUntilExit()
            guard p.terminationStatus==85 else {throw Failure("Test CD failed to boot. VM exit \(p.terminationStatus)")}
            print("x64 virtual boot, 8-sector catalog passed")
        }
        var refused=false
        do {try job.result()}catch {refused=true}
        precondition(refused)
        let tag=try run(tool("ntfscat"),["-q",job.transfer.path,"/"+job.tag])
        precondition(String(decoding:tag,as:UTF8.self)==job.token)
        var f=Files()
        try f.put("success.txt",Data((job.token+"\r\n").utf8),dir)
        try f.writeNT(job.transfer,dir)
        try insert(job.transfer,job.control,MiB)
        try fm.removeItem(at:job.transfer)
        try job.result()
        print(task.rawValue,"packaging and marker tests passed")
    }
    let empty=tmp.appendingPathComponent("empty")
    try sparse(empty,32*MiB)
    precondition((try? requireFFU(empty))==nil)
    precondition((try? inspectOutput(empty,.refs,false))==nil)
    precondition((try? inspectOutput(empty,.portable,true))==nil)
    print("Invalid outputs correctly rejected")
 }
}
