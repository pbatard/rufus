import Foundation
@main struct ReleaseTest {
    static func main()throws {
        let all=try Edition.all()
        let shells=try ShellRelease.images(asset("Shell.json"))
        precondition(all.count==8 && shells.count==27)
        print(all.count,"Windows entries",all.map{$0.languages.count}.reduce(0,+),"language selections",shells.count,"Shell images")
        precondition(!microsoftISO(URL(string:"https://host.microsoft.com.bad.org/file.iso")!))
        let tmp=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:false)
        defer {try? fm.removeItem(at:tmp)}
        if CommandLine.arguments.contains("--live"){
            let first=all[0]
            let html=String(decoding:try metadata(first.page),as:UTF8.self)
            let id=first.product(html)!
            let langs=try first.live(id,UUID().uuidString)
            print("Microsoft",id,langs.count,"languages",hashes(html).count,"checksums")
            let releases=(try? ShellRelease.images(metadata("https://api.github.com/repos/pbatard/UEFI-Shell/releases?per_page=100"))) ?? shells
            let image=releases.first{$0.name.hasSuffix("RELEASE.iso")}!
            let file=tmp.appendingPathComponent(image.name)
            try downloadImage(URL(string:image.browser_download_url)!,file,64*MiB,image.size,hashes(image.digest ?? ""),true){s,_ in if s.contains("verified"){print(s)}}
            print(image.name,try fileLength(file))
        } else if CommandLine.arguments.count>1 {
            let dir=URL(fileURLWithPath:CommandLine.arguments[1])
            let no=try Update.check(dir,4)
            precondition(no==nil)
            let u=try Update.check(dir,3)!
            let tampered=try String(contentsOf:dir.appendingPathComponent("release.json"),encoding:.utf8).replacingOccurrences(of:"\"build\" : 4",with:"\"build\" : 8")
            precondition((try? Update.verify(Data(tampered.utf8)))==nil)
            precondition((try? u.matches(Data("bad".utf8)))==nil)
            let app=tmp.appendingPathComponent("Mock.app")
            try fm.createDirectory(at:app,withIntermediateDirectories:false)
            let new=try u.stage(dir,app)
            try u.install(new,app)
            try u.validate(app)
            print("Signed archive, rollback, tamper rejection, extraction and app swap passed")
        }
    }
}
