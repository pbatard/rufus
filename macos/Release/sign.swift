import Foundation
import CryptoKit
let args=CommandLine.arguments
guard args.count==4 else {fatalError("Usage: swift Release/sign.swift KEY PUBLIC_KEY FEED_DIRECTORY")}
let keyURL=URL(fileURLWithPath:args[1]),pub=URL(fileURLWithPath:args[2]),dir=URL(fileURLWithPath:args[3])
let key:Curve25519.Signing.PrivateKey
if FileManager.default.fileExists(atPath:keyURL.path) {
    key=try .init(rawRepresentation:Data(contentsOf:keyURL))
} else {
    guard !FileManager.default.fileExists(atPath:pub.path) else {fatalError("Existing public key requires the corresponding signing key")}
    key = .init()
    try key.rawRepresentation.write(to:keyURL,options:.withoutOverwriting)
    try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:keyURL.path)
    try key.publicKey.rawRepresentation.write(to:pub,options:.withoutOverwriting)
}
let trusted=try Data(contentsOf:pub)
precondition(key.publicKey.rawRepresentation==trusted)
let archive=dir.appendingPathComponent("Rufus.zip")
if FileManager.default.fileExists(atPath:archive.path){
    let plist=try PropertyListSerialization.propertyList(from:Data(contentsOf:URL(fileURLWithPath:"Info.plist")),format:nil) as! [String:Any]
    let build=Int(plist["CFBundleVersion"] as! String)!
    let data=try Data(contentsOf:archive)
    let hash=SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
    let sig=try key.signature(for:Data("local.rufus.macport\n\(build)\n\(hash)".utf8))
    let json=try JSONSerialization.data(withJSONObject:["build":build,"sha256":hash,"signature":sig.base64EncodedString()],options:.prettyPrinted)
    try json.write(to:dir.appendingPathComponent("release.json"),options:.atomic)
}
