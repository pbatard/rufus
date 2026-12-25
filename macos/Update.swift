import Foundation
import CryptoKit
import Darwin

struct Update:Decodable {
    let build:Int,sha256:String,signature:Data
    static func read(_ url:URL,_ limit:Int)throws->Data {
        if url.isFileURL {
            guard try fileLength(url)<=limit else {throw Failure("Update exceeds size limit.")}
            return try Data(contentsOf:url)
        }
        guard url.scheme=="https",url.host != nil,url.user==nil,url.password==nil else {throw Failure("Use an HTTPS update folder.")}
        return try metadata(url.absoluteString,limit:limit)
    }
    static func verify(_ data:Data)throws->Update {
        let u=try JSONDecoder().decode(Update.self,from:data)
        let key=try Curve25519.Signing.PublicKey(rawRepresentation:asset("Update.pub"))
        guard u.build>0,u.sha256.count==64,key.isValidSignature(u.signature,for:Data("local.rufus.macport\n\(u.build)\n\(u.sha256)".utf8)) else {throw Failure("Untrusted update signature.")}
        return u
    }
    static func check(_ dir:URL,_ current:Int)throws->Update? {
        let u=try verify(read(dir.appendingPathComponent("release.json"),65536))
        return u.build>current ? u:nil
    }
    func matches(_ data:Data)throws {
        guard shaHex(SHA256.hash(data:data))==sha256 else {throw Failure("Update archive checksum mismatch.")}
    }
    func stage(_ dir:URL,_ app:URL)throws->URL {
        let data=try Self.read(dir.appendingPathComponent("Rufus.zip"),128*1024*1024)
        try matches(data)
        let tmp=app.deletingLastPathComponent().appendingPathComponent(".rufus-"+UUID().uuidString)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do {
            let archive=tmp.appendingPathComponent("Rufus.zip")
            try data.write(to:archive,options:.withoutOverwriting)
            try run("/usr/bin/ditto",["-x","-k",archive.path,tmp.path])
            let new=tmp.appendingPathComponent("Rufus for Mac.app")
            try validate(new)
            return new
        }catch{try? fm.removeItem(at:tmp);throw error}
    }
    func validate(_ new:URL)throws {
        let plist=try PropertyListSerialization.propertyList(from:Data(contentsOf:new.appendingPathComponent("Contents/Info.plist")),format:nil) as? Info
        guard plist?["CFBundleIdentifier"] as? String=="local.rufus.macport",
              plist?["CFBundleExecutable"] as? String=="RufusMac",
              plist?["CFBundleVersion"] as? String==String(build),
              try Data(contentsOf:new.appendingPathComponent("Contents/Resources/Update.pub"))==asset("Update.pub") else {throw Failure("Wrong application or version in update.")}
        try run("/usr/bin/codesign",["--verify","--deep","--strict",new.path])
    }
    func install(_ new:URL,_ app:URL)throws {
        // Re-extract the authenticated bytes at quit. Never install a stale unpacked tree.
        let fresh=try stage(new.deletingLastPathComponent(),app)
        defer {try? fm.removeItem(at:fresh.deletingLastPathComponent())}
        guard renamex_np(fresh.path,app.path,UInt32(RENAME_SWAP))==0 else {throw Failure("Update could not replace the application. Check folder permissions.")}
    }
}
