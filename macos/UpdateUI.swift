import AppKit
extension Interface {
    var feed:URL {
        if let s=UserDefaults.standard.string(forKey:"releaseChannel"),let url=URL(string:s),url.scheme=="https" {return url}
        return Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Rufus Updates")
    }
    func setupUpdates(_ menu:NSMenu){
        UserDefaults.standard.register(defaults:["automaticUpdates":true])
        menu.addItem(withTitle:"Updates…",action:#selector(updatePreferences),keyEquivalent:"").target=self
        updateTimer=Timer.scheduledTimer(withTimeInterval:3600,repeats:true){[weak self] _ in self?.checkUpdate(false)}
        DispatchQueue.main.asyncAfter(deadline:.now()+3){[weak self] in self?.checkUpdate(false)}
    }
    @objc func updatePreferences(){
        let defaults=UserDefaults.standard
        let a=NSAlert();a.messageText="Rufus for Mac · Updates"
        a.informativeText="Only releases signed for this Mac port can install. Leave the address blank to use the Rufus Updates folder beside this app. No public Mac feed is hosted."+(pending==nil ? "":"\nA verified update is ready for the next quit.")
        let box=NSButton(checkboxWithTitle:"Check daily and install signed updates on quit",target:nil,action:nil)
        box.state=defaults.bool(forKey:"automaticUpdates") ? .on:.off
        let field=NSTextField(string:defaults.string(forKey:"releaseChannel") ?? "");field.placeholderString="Optional HTTPS release folder"
        let stack=NSStackView(views:[box,field]);stack.orientation = .vertical;stack.alignment = .leading;stack.frame=NSRect(x:0,y:0,width:390,height:64);field.widthAnchor.constraint(equalToConstant:380).isActive=true;a.accessoryView=stack
        a.addButton(withTitle:"Save");a.addButton(withTitle:"Cancel");a.addButton(withTitle:"Check Now")
        let choice=a.runModal()
        guard choice == .alertFirstButtonReturn || choice == .alertThirdButtonReturn else{return}
        let s=field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        if !s.isEmpty {
            guard let url=URL(string:s),url.scheme=="https",url.host != nil,url.user==nil,url.password==nil,url.query==nil,url.fragment==nil else{alert("Enter an HTTPS folder address.");return}
        }
        defaults.set(s,forKey:"releaseChannel");defaults.set(box.state == .on,forKey:"automaticUpdates")
        if box.state == .off,let (_,new)=pending {try? fm.removeItem(at:new.deletingLastPathComponent());pending=nil}
        if choice == .alertThirdButtonReturn {checkUpdate(true)}
    }
    func checkUpdate(_ manual:Bool){
        let defaults=UserDefaults.standard
        guard !checkingUpdate,pending==nil,!busy else {if manual {alert("An operation is in progress or an update is staged.")};return}
        let dir=feed
        if !manual {
            guard defaults.bool(forKey:"automaticUpdates") else{return}
            if let last=defaults.object(forKey:"lastSignedCheck") as? Date,Date().timeIntervalSince(last)<86400 {return}
        }
        checkingUpdate=true
        let app=Bundle.main.bundleURL,build=Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0") ?? 0
        DispatchQueue.global(qos:.utility).async {
            do {
                let update=try Update.check(dir,build)
                let new=try update?.stage(dir,app)
                DispatchQueue.main.async {
                    self.checkingUpdate=false
                    defaults.set(Date(),forKey:"lastSignedCheck")
                    var message="No newer signed build in "+dir.lastPathComponent+"."
                    if let update,let new {
                        if self.feed != dir || (!manual && !defaults.bool(forKey:"automaticUpdates")) {try? fm.removeItem(at:new.deletingLastPathComponent());return}
                        if manual {
                            let a=NSAlert();a.messageText="Install build \(update.build) on quit?";a.addButton(withTitle:"Install on Quit");a.addButton(withTitle:"Cancel")
                            if a.runModal() != .alertFirstButtonReturn {try? fm.removeItem(at:new.deletingLastPathComponent());return}
                        }
                        self.pending=(update,new);message="Verified build \(update.build) will install on quit."
                    }
                    self.log+=message+"\n";if manual {self.alert(message)}
                }
            }catch{
                DispatchQueue.main.async {self.checkingUpdate=false;let msg="Update check failed. "+error.localizedDescription;self.log+=msg+"\n";if manual {self.alert(msg)}}
            }
        }
    }
    func applicationWillTerminate(_ notification:Notification){
        guard !busy,let (update,new)=pending else{return}
        do {try update.install(new,Bundle.main.bundleURL);try? fm.removeItem(at:new.deletingLastPathComponent())}
        catch {try? fm.removeItem(at:new.deletingLastPathComponent());alert(error.localizedDescription)}
    }
}
