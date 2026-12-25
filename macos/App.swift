// GPL-3.0-or-later. Independent macOS adaptation of the Rufus main dialog.
import AppKit
import UniformTypeIdentifiers

let ink=NSColor(white:0.07,alpha:1),bg=NSColor(white:0.935,alpha:1),edge=NSColor(white:0.73,alpha:1)
let title="Rufus for Mac"
func font(_ n:CGFloat)->NSFont {NSFont(name:"Segoe UI",size:n) ?? NSFont.systemFont(ofSize:n)}
final class CenteredClip:NSClipView {
    override var isFlipped:Bool {true}
    override func constrainBoundsRect(_ proposed:NSRect)->NSRect {
        var rect=super.constrainBoundsRect(proposed)
        if let doc=documentView {
            if rect.width>doc.frame.width {rect.origin.x=floor((doc.frame.width-rect.width)/2)}
            if rect.height>doc.frame.height {rect.origin.y=floor((doc.frame.height-rect.height)/2)}
        }
        return rect
    }
}
final class Canvas:NSView {
    override var isFlipped:Bool {true}
    var dropped:((URL)->Void)?
    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {.copy}
    override func performDragOperation(_ sender:NSDraggingInfo)->Bool {
        guard let u=NSURL(from:sender.draggingPasteboard) as URL? else {return false}
        dropped?(u);return true
    }
}
class Action:NSButton {
    var click:(()->Void)?
    @objc func fire(){click?()}
    override func mouseDown(with event:NSEvent){
        if isEnabled {super.mouseDown(with:event)}
    }
}
class Entry:NSMenuItem {
    var click:(()->Void)?
    @objc func fire(){click?()}
}
class Interface:NSObject,NSApplicationDelegate,NSTextFieldDelegate,NSWindowDelegate {
    let window=NSWindow(contentRect:NSRect(x:0,y:0,width:475,height:550),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
    let view=Canvas()
    let scroll=NSScrollView()
    func windowShouldClose(_ sender:NSWindow)->Bool {!busy}
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {true}
    var options=Options(),drives=[Drive](),device:Drive?,source:URL?
    var includeSHA512=true
    var updateTimer:Timer?,checkingUpdate=false,pending:(Update,URL)?
    var showDrive=false,showFormat=false,hard=false,busy=false,scanning=false
    var log="Rufus macOS port 1.4.2 · Based on Rufus 067e3d3\n",status="",message="",fraction:Double?,started=Date(),elapsed=""
    var bar=NSTextField(),footer=NSTextField(),clock=NSTextField(),fill=NSView(),timer:Timer?,cancelButton:Action?
    var languages=[String](),language=UserDefaults.standard.string(forKey:"lang") ?? "English (English)",words=[String:[String:String]]()
    var y:CGFloat=0
    func t(_ key:String)->String {words[language]?[key] ?? words[languages[0]]?[key] ?? key}
    func translations(){
        let loc=String(decoding:(try? asset("rufus.loc")) ?? Data(),as:UTF8.self)
        var lang=""
        for line in loc.split(whereSeparator:{$0.isNewline}) {
            if line.hasPrefix("l \"") {let fields=line.components(separatedBy:"\"");lang=fields[3];languages.append(lang);words[lang]=[:]}
            if line.hasPrefix("t "),let i=line.firstIndex(of:"\""),let j=line.lastIndex(of:"\""),i<j {
                let key=String(line.split(separator:" ")[1])
                if words[lang]?[key]==nil {words[lang]?[key]=String(line[line.index(after:i)..<j]).replacingOccurrences(of:"&",with:"")}
            }
        }
    }
    func applicationDidFinishLaunching(_ notification:Notification){
        translations()
        let menu=NSMenu(),root=NSMenuItem();menu.addItem(root);let sub=NSMenu();root.submenu=sub
        sub.addItem(withTitle:"About Rufus for Mac",action:#selector(about),keyEquivalent:"").target=self
        setupUpdates(sub)
        sub.addItem(withTitle:"Quit Rufus",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let edit=NSMenuItem();menu.addItem(edit);edit.submenu=NSMenu(title:"Edit")
        for (s,k) in [("Cut","x"),("Copy","c"),("Paste","v"),("Select All","a")] {
            edit.submenu?.addItem(withTitle:s,action:NSSelectorFromString(s=="Select All" ? "selectAll:" : s.lowercased()+":"),keyEquivalent:k)
        }
        NSApp.mainMenu=menu
        window.title=title;window.delegate=self;window.isReleasedWhenClosed=false
        window.collectionBehavior = [.fullScreenPrimary]
        sub.addItem(withTitle:"Close",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w").target=window
        sub.addItem(withTitle:"Minimize",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m").target=window
        window.appearance=NSAppearance(named:.aqua)
        scroll.contentView=CenteredClip()
        scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
        scroll.scrollerStyle = .overlay;scroll.backgroundColor=bg
        scroll.documentView=view;window.contentView=scroll
        view.registerForDraggedTypes([.fileURL]);view.dropped={ [weak self] u in if self?.busy==false {self?.select(u)}}
        render();window.center();window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true);refresh()
        NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] e in
            guard let self, self.window.isKeyWindow, !self.busy, !self.scanning,
                  !(self.window.firstResponder is NSTextView), !e.isARepeat,
                  e.modifierFlags.intersection([.command,.option,.control,.shift]) == .option,
                  let key=e.characters(byApplyingModifiers:[])?.lowercased() else {return e}
            switch key {
            case "f":self.showDrive=true;self.toggleFixed()
            case "e" where self.options.mode == .iso && self.options.windows && !self.options.portable:
                self.options.gpt=false;self.options.bios.toggle();self.options.legacy=false;self.render()
            case "h":
                self.includeSHA512.toggle();self.message=self.includeSHA512 ? "SHA-512 enabled":"SHA-512 disabled";self.render()
            case "b":
                self.showFormat=true;self.options.scan=true;self.options.passes=self.options.passes==5 ? 1:5;self.render()
            default:return e
            }
            return nil
        }
        timer=Timer.scheduledTimer(withTimeInterval:1,repeats:true){ [weak self] _ in
            guard let self,self.busy else{return}
            let s=Int(Date().timeIntervalSince(self.started));self.elapsed=String(format:"%02d:%02d:%02d",s/3600,s/60%60,s%60);self.clock.stringValue=self.elapsed
        }
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(changed),name:NSWorkspace.didMountNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(changed),name:NSWorkspace.didUnmountNotification,object:nil)
    }
    func toggleFixed(){
        guard !busy,!scanning else{return}
        hard.toggle();device=nil;drives=[];render();refresh()
    }
    @objc func changed(){if !busy && !scanning {refresh()}}
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {busy ? .terminateCancel : .terminateNow}
    func refresh(){
        if busy || scanning {return}
        scanning=true;let fixed=hard
        DispatchQueue.global().async {
            do {
                let found=try Drive.list(fixed)
                DispatchQueue.main.async {
                    self.drives=found;self.scanning=false
                    if let old=self.device,!found.contains(old){self.device=nil}
                    if self.device==nil && found.count==1 && found[0].removable {self.device=found[0]}
                    self.render()
                }
            }catch {DispatchQueue.main.async{self.scanning=false;self.alert(error.localizedDescription)}}
        }
    }
    func rect(_ x:CGFloat,_ top:CGFloat,_ w:CGFloat,_ h:CGFloat,_ color:NSColor)->NSView {
        let v=NSView(frame:NSRect(x:x,y:top,width:w,height:h));v.wantsLayer=true;v.layer?.backgroundColor=color.cgColor;view.addSubview(v);return v
    }
    @discardableResult func text(_ s:String,_ x:CGFloat,_ top:CGFloat,_ w:CGFloat,_ n:CGFloat=12,_ color:NSColor=ink)->NSTextField {
        let v=NSTextField(labelWithString:s);v.font=font(n);v.textColor=color;v.lineBreakMode = .byTruncatingTail;v.frame=NSRect(x:x,y:top,width:w,height:n+5);v.toolTip=s;view.addSubview(v);return v
    }
    func section(_ key:String){
        let s=t(key),v=text(s,14,y,390,18.5)
        v.font = .systemFont(ofSize:18.5,weight:.medium)
        let x=min(405,ceil(v.intrinsicContentSize.width)+24)
        _=rect(x,y+13,461-x,1.5,ink);y+=29
    }
    @discardableResult func button(_ s:String,_ x:CGFloat,_ top:CGFloat,_ w:CGFloat,_ enabled:Bool=true,_ framed:Bool=true,_ action:@escaping ()->Void)->Action{
        let b=Action(frame:NSRect(x:x,y:top,width:w,height:21))
        b.isBordered=false;b.title=s;b.font=font(12);b.target=b;b.action=#selector(Action.fire);b.click=action;b.isEnabled=enabled
        if framed {b.wantsLayer=true;b.layer?.backgroundColor=NSColor(white:0.979,alpha:1).cgColor;b.layer?.borderColor=edge.cgColor;b.layer?.borderWidth=0.5;b.layer?.cornerRadius=2}
        view.addSubview(b);return b
    }
    func icon(_ name:String,_ x:CGFloat,_ top:CGFloat,_ tip:String,_ enabled:Bool=true,_ action:@escaping ()->Void) {
        let b=button("",x,top,21,enabled,false,action);b.image=NSImage(contentsOf:resources.appendingPathComponent(name+"-16.png"));b.toolTip=tip
    }
    func popup(_ items:[String],_ current:String,_ x:CGFloat,_ top:CGFloat,_ w:CGFloat,_ select:@escaping(Int)->Void){
        guard !items.isEmpty else{return}
        let menu=NSMenu()
        for (i,s) in items.enumerated(){
            let e=Entry(title:s,action:#selector(Entry.fire),keyEquivalent:"");e.target=e;e.click={select(i)};e.state=s==current ? .on : .off;menu.addItem(e)
        }
        menu.minimumWidth=w;menu.font=font(12);menu.popUp(positioning:nil,at:NSPoint(x:x,y:top+21),in:view)
    }
    func combo(_ s:String,_ x:CGFloat,_ top:CGFloat,_ w:CGFloat,_ items:[String],_ select:@escaping(Int)->Void){
        let enabled = !busy && !items.isEmpty
        let b=button("",x,top,w,enabled){[unowned self] in popup(items,s,x,top,w,select)}
        b.layer?.backgroundColor=(enabled ? NSColor.white : NSColor(white:0.96,alpha:1)).cgColor
        let label=NSTextField(labelWithString:s);label.font=font(12);label.textColor=enabled ? ink : .gray;label.lineBreakMode = .byTruncatingMiddle;label.frame=NSRect(x:3,y:3,width:w-22,height:16);b.addSubview(label);b.toolTip=s
        let arrow=NSImageView(image:NSImage(systemSymbolName:"chevron.down",accessibilityDescription:"Menu")!);arrow.frame=NSRect(x:w-14,y:5,width:10,height:10);arrow.contentTintColor = .gray;b.addSubview(arrow)
        b.setAccessibilityLabel(s)
    }
    func toggle(_ s:String,_ value:Bool,_ enabled:Bool=true,_ action:@escaping()->Void){
        let b=button(s,14,y,443,enabled && !busy,false,action);b.setButtonType(.switch);b.state=value ? .on : .off;b.alignment = .left;b.font=font(12);y+=20
    }
    func disclosure(_ key:String,_ value:Bool,_ action:@escaping()->Void){
        let s=t(value ? "MSG_122":"MSG_121").replacingOccurrences(of:"%s",with:t(key))
        let b=button((value ? " ︿  " : " ﹀  ")+s,14,y,446,!busy,false,action);b.alignment = .left;b.contentTintColor = .darkGray;y+=27
    }
    func render(){
        view.subviews.forEach{$0.removeFromSuperview()}
        window.standardWindowButton(.closeButton)?.isEnabled = !busy
        y=13;section("IDS_DRIVE_PROPERTIES_TXT")
        text(t("IDS_DEVICE_TXT"),14,y,440);y+=16
        combo(device?.title ?? "",14,y,414,drives.map{$0.title}+["Refresh devices"]){[unowned self] i in
            if i==drives.count {refresh()} else {device=drives[i];render()}
        }
        icon("save",435,y,"Save device as IMG, VHD, VHDX or FFU",device != nil && !busy){[unowned self] in save()}
        y+=28;text(t("IDS_BOOT_SELECTION_TXT"),14,y,440);y+=16
        let items=[t("MSG_279"),source?.lastPathComponent ?? t("MSG_281").replacingOccurrences(of:"%s",with:t("MSG_280")),"FreeDOS","MS-DOS (from folder…)"]
        combo(items[options.mode.rawValue],14,y,309,items){[unowned self] i in
            if i==3 {
                let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true
                panel.message="Choose your MS-DOS 7.1 boot files folder containing IO.SYS, MSDOS.SYS and COMMAND.COM."
                guard panel.runModal() == .OK,let folder=panel.url else{return}
                options.dosSource=folder
            }
            options.mode=Mode(rawValue:i)!;options.portable=false;options.ffu=i==1 && source?.pathExtension.lowercased()=="ffu";options.fs="FAT32";options.gpt=false;options.cluster=0;options.bios=false;options.legacy=false;options.label=["UNTITLED","WINSETUP","FREEDOS","MSDOS"][i];render()
        }
        icon("hash",332,y,includeSHA512 ? "Compute MD5, SHA-1, SHA-256 and SHA-512":"Compute MD5, SHA-1 and SHA-256",!busy && source != nil){[unowned self] in hash()}
        button(t("IDC_SELECT").uppercased(),365,y,80,!busy){[unowned self] in browse()}
        let row=y
        button("▾",445,y,16,!busy){[unowned self] in downloads(row)}
        y+=28
        let iso=options.mode == .iso,raw=options.rawMode && source != nil,dos=options.mode == .dos || options.mode == .msdos
        if iso && source != nil {
            text(t("IDS_IMAGE_OPTION_TXT"),14,y,440);y+=16
            let modes=[t("MSG_117"),"Write in DD Image mode",source?.lastPathComponent.lowercased().hasPrefix("uefi-shell-")==true ? "UEFI Shell":"Linux ISO","Linux ISO with persistence",t("MSG_118")]
            combo(options.ffu ? "Apply FFU disk image" : modes[options.portable ? 4 : options.windows ? 0 : options.linux ? (options.persist ? 3:2):1],14,y,447,source?.pathExtension.lowercased()=="iso" ? modes : []){[unowned self] i in options.windows=i==0 || i==4;options.portable=i==4;options.linux=i==2 || i==3;options.persist=i==3;options.fs=i==4 ? "NTFS":"FAT32";options.bios=false;options.legacy=false;options.cluster=0;options.label=i==4 ? "WINDOWS":options.linux ? "LINUX":"WINSETUP";if i==4 {options.gpt=true};render()}
            y+=28
        }
        text(t("IDS_PARTITION_TYPE_TXT"),14,y,202);text(t("IDS_TARGET_SYSTEM_TXT"),257,y,204);y+=16
        combo(raw ? "From image" : options.gpt ? "GPT":"MBR",14,y,204,dos || raw ? []:["MBR","GPT"]){[unowned self] i in options.gpt=i==1;if options.gpt {options.bios=false;options.legacy=false};render()}
        let targets=["UEFI (non CSM)","BIOS or UEFI"]
        let target=raw ? "From image" : dos ? "BIOS (or UEFI-CSM)" : iso ? targets[options.bios || (options.portable && !options.gpt) ? 1:0] : options.gpt ? "UEFI" : "BIOS or UEFI"
        combo(target,257,y,204,iso && (options.windows || options.linux) && !options.portable && !options.gpt ? targets:[]){[unowned self] i in options.bios=i==1;options.legacy=false;render()}
        y+=26
        disclosure("MSG_119",showDrive){[unowned self] in showDrive.toggle();render()}
        if showDrive {
            toggle(t("IDC_LIST_USB_HDD"),hard){[unowned self] in toggleFixed()}
            toggle(t("IDC_OLD_BIOS_FIXES"),options.legacy,dos || (iso && options.windows && options.bios)){[unowned self] in options.legacy.toggle()}
            toggle(t("IDC_UEFI_MEDIA_VALIDATION"),options.validation && iso && options.windows && !options.portable,iso && options.windows && !options.portable){[unowned self] in options.validation.toggle()}
        }
        section("IDS_FORMAT_OPTIONS_TXT")
        text(t("IDS_LABEL_TXT"),14,y,440);y+=16
        let field=NSTextField(frame:NSRect(x:14,y:y,width:447,height:21));field.stringValue=raw ? "From image":options.label;field.font=font(12);field.delegate=self;field.isEnabled = !raw && !busy;field.isBezeled=false;field.isBordered=true;field.bezelStyle = .squareBezel;view.addSubview(field)
        y+=28;text(t("IDS_FILE_SYSTEM_TXT"),14,y,202);text(t("IDS_CLUSTER_SIZE_TXT"),257,y,204);y+=16
        let formats=options.mode == .none ? ["FAT32","ExFAT","NTFS","UDF","ext2","ext3","ext4","ReFS"] : iso && !raw && !options.portable && source != nil ? ["FAT32","NTFS"]:[]
        combo(raw ? "From image":options.fs,14,y,204,formats){[unowned self] i in options.fs=formats[i];options.cluster=0;render()}
        let customSize=dos || (!raw && !options.portable && ["FAT32","NTFS","ReFS"].contains(options.fs))
        let sizes=options.fs=="ReFS" ? [0,4096,65536]:[0,512,1024,2048,4096,8192,16384,32768],values=sizes.map{$0==0 ? "Default" : "\($0) bytes"}
        combo(raw ? "From image":customSize ? values[sizes.firstIndex(of:options.cluster)!] : "Default",257,y,204,customSize ? values:[]){[unowned self] i in options.cluster=sizes[i];render()}
        y+=26;disclosure("MSG_120",showFormat){[unowned self] in showFormat.toggle();render()}
        if showFormat {
            toggle(t("IDC_QUICK_FORMAT"),!options.staged && (dos || options.quick),!raw && !dos && !options.staged){[unowned self] in options.quick.toggle()}
            let icons = options.deployment == nil && !raw && !options.fs.hasPrefix("ext") && options.fs != "UDF"
            toggle(t("IDC_EXTENDED_LABEL"),options.icon && icons,icons){[unowned self] in options.icon.toggle()}
            toggle(t("IDC_BAD_BLOCKS"),options.scan){[unowned self] in options.scan.toggle();render()}
            let passes=["1 pass","2 passes","3 passes","4 passes","Full write + verify"]
            combo(passes[options.passes-1],257,y-20,204,options.scan ? passes:[]){[unowned self] i in options.passes=i+1;render()}
        }
        section("IDS_STATUS_TXT");y+=6
        let rail=rect(14,y,447,20,NSColor(white:0.90,alpha:1));rail.layer?.borderColor=edge.cgColor;rail.layer?.borderWidth=0.5
        fill=rect(15,y+1,0,18,NSColor(srgbRed:0.01,green:0.68,blue:0.17,alpha:1))
        bar=text("",16,y+2,443);bar.alignment = .center;y+=42
        let toolbar=y
        icon("lang",13,y,"Change language",!busy){[unowned self] in popup(languages,language,13,toolbar,120){[unowned self] i in language=languages[i];UserDefaults.standard.set(language,forKey:"lang");render()}}
        icon("info",42,y,"About"){[unowned self] in about()}
        icon("settings",70,y,"Settings",!busy){[unowned self] in settings()}
        icon("log",99,y,"View log"){[unowned self] in display("Log",log)}
        button(t("IDC_START").uppercased(),257,y,96,!busy && device != nil && (!iso || source != nil)){[unowned self] in start()}
        cancelButton=button(t(busy ? "MSG_007":"IDCANCEL").uppercased(),365,y,96,true){[unowned self] in
            if busy {stopFlag.cancel();cancelButton?.isEnabled=false;footer.stringValue="Stopping after current operation…"} else {NSApp.terminate(nil)}
        }
        y+=42;_=rect(0,y,475,0.5,edge);_=rect(416,y,0.5,23,edge)
        footer=text("",6,y+4,404,11.5);clock=text(elapsed,420,y+4,51,11.5);clock.alignment = .center
        if busy {cancelButton?.isEnabled=false}
        y+=23;update()
        let previous=view.frame.height
        view.setFrameSize(NSSize(width:475,height:y))
        window.contentMinSize=NSSize(width:475,height:min(y,460))
        if !window.styleMask.contains(.fullScreen),previous==0 || (previous != y && scroll.frame.height<=previous+1) {
            let old=window.frame
            let height=window.frameRect(forContentRect:view.bounds).height
            let visible=window.screen?.visibleFrame ?? NSScreen.main!.visibleFrame
            let h=min(height,visible.height)
            window.setFrame(NSRect(x:old.minX,y:max(visible.minY,min(old.maxY,visible.maxY)-h),width:max(475,old.width),height:h),display:true)
        }
        scroll.contentView.scroll(to:scroll.contentView.bounds.origin)
    }
    func controlTextDidChange(_ obj:Notification){if let field=obj.object as? NSTextField {options.label=field.stringValue.uppercased()}}
    func update(){
        bar.stringValue=status.isEmpty ? t("MSG_210"):status
        fill.frame.size.width=445*(fraction ?? 0)
        bar.textColor=(fraction ?? 0)>0.65 ? .white:ink
        footer.stringValue=message.isEmpty ? t(drives.count==1 ? "MSG_208":"MSG_209").replacingOccurrences(of:"%d",with:String(drives.count)) : message
        footer.toolTip=footer.stringValue
    }
    func alert(_ s:String){
        let a=NSAlert();a.messageText="Rufus for Mac";a.informativeText=s;a.runModal()
    }
    @objc func about() {
        let alert = NSAlert()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.4.2"
        alert.messageText = "Rufus for Mac \(version) · Unofficial"
        alert.informativeText = """
        Mac port by Chinmay S (@chinmay6537).

        Based on Rufus by Pete Batard and contributors, revision 067e3d3. GPL v3 or later. Includes wimlib and FreeDOS. Toolbar icons by Axialis.
        """
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "License")
        alert.addButton(withTitle: "Chinmay’s GitHub")
        switch alert.runModal() {
        case .alertSecondButtonReturn:
            NSWorkspace.shared.open(resources.appendingPathComponent("license.txt"))
        case .alertThirdButtonReturn:
            NSWorkspace.shared.open(URL(string: "https://github.com/chinmay6537")!)
        default:
            break
        }
    }
    func display(_ title:String,_ value:String){
        let a=NSAlert();a.messageText=title
        let scroll=NSScrollView(frame:NSRect(x:0,y:0,width:490,height:255));scroll.hasVerticalScroller=true
        let v=NSTextView(frame:scroll.bounds);v.isEditable=false;v.font=NSFont.monospacedSystemFont(ofSize:12,weight:.regular);v.string=value;v.isVerticallyResizable=true;v.textContainer?.widthTracksTextView=true
        scroll.documentView=v;a.accessoryView=scroll;a.addButton(withTitle:"Close");a.addButton(withTitle:"Copy");a.addButton(withTitle:"Save…")
        switch a.runModal(){
        case .alertSecondButtonReturn:NSPasteboard.general.clearContents();NSPasteboard.general.setString(value,forType:.string)
        case .alertThirdButtonReturn:
            let panel=NSSavePanel();panel.nameFieldStringValue=title+".txt"
            if panel.runModal() == .OK,let url=panel.url {do {try value.write(to:url,atomically:true,encoding:.utf8)}catch{alert(error.localizedDescription)}}
        default:break
        }
    }
    func settings(){
        let a=NSAlert();a.messageText="Windows User Experience"
        a.informativeText="Apply these options to Windows installation media using autounattend.xml. Setup changes depend on the Windows build. Skipping hardware checks may leave the PC unsupported."
        let boxes=["Set regional preferences to the same values as this Mac","Skip privacy questions","Hide online account and wireless setup screens","Skip Windows 11 TPM, Secure Boot and RAM setup checks"].map{NSButton(checkboxWithTitle:$0,target:nil,action:nil)}
        for (b,v) in zip(boxes,[options.regional,options.privacy,options.offline,options.lab]){b.state=v ? .on:.off}
        let stack=NSStackView(views:boxes);stack.orientation = .vertical;stack.alignment = .leading;stack.frame=NSRect(x:0,y:0,width:410,height:110);a.accessoryView=stack
        a.addButton(withTitle:"OK");a.addButton(withTitle:"Cancel")
        a.addButton(withTitle:"Use XML…")
        if let url=options.custom {a.informativeText+="\nUsing "+url.lastPathComponent+". OK restores the options below."}
        let result=a.runModal()
        if result == .alertFirstButtonReturn {options.custom=nil;options.regional=boxes[0].state == .on;options.privacy=boxes[1].state == .on;options.offline=boxes[2].state == .on;options.lab=boxes[3].state == .on}
        if result == .alertThirdButtonReturn {
            let p=NSOpenPanel();p.allowedContentTypes=[.xml];p.message="Use only a trusted answer file. It can run commands or erase disks during Windows Setup."
            if p.runModal() == .OK,let url=p.url {do {var selected=options;selected.custom=url;_=try selected.answer("amd64");options=selected} catch {alert(error.localizedDescription)}}
        }
    }
    func download(){
        let a=NSAlert();a.messageText="Download disk image"
        a.informativeText="Paste a direct HTTPS image link from a trusted publisher. Check its checksum before writing."
        let field=NSTextField(frame:NSRect(x:0,y:0,width:380,height:24));field.placeholderString="https://"
        a.accessoryView=field;a.window.initialFirstResponder=field
        a.addButton(withTitle:"Download");a.addButton(withTitle:"Cancel")
        guard a.runModal() == .alertFirstButtonReturn else{return}
        guard let link=URL(string:field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)),link.scheme?.lowercased()=="https",link.host != nil,link.user==nil,link.password==nil else {alert("Enter a direct HTTPS URL.");return}
        saveImage(link)
    }
    func browse(){
        let panel=NSOpenPanel();panel.allowedContentTypes=["img","raw","bin","iso","gz","bz2","zip","7z","xz","zst","zstd","lzma","vhd","vhdx","ffu"].compactMap{UTType(filenameExtension:$0)}
        if panel.runModal() == .OK,let url=panel.url {select(url)}
    }
    func select(_ url:URL){
        let u=url.resolvingSymlinksInPath()
        do {
            let n=try inputSize(u)
            let isFFU=u.pathExtension.lowercased()=="ffu"
            if isFFU {try requireFFU(u)}
            source=u;options.portable=false;options.ffu=isFFU;options.mode = .iso;options.linux=false;options.persist=false;options.legacy=false;options.bios=false;options.cluster=0;options.fs="FAT32";options.windows=false
            if u.pathExtension.lowercased()=="iso" {
                let file=try FileHandle(forReadingFrom:u)
                defer {try? file.close()}
                let header=try file.read(upToCount:512) ?? Data()
                options.windows=header.suffix(2) != Data([0x55,0xaa]) || u.lastPathComponent.lowercased().contains("win")
                if u.lastPathComponent.lowercased().hasPrefix("uefi-shell-"){options.windows=false;options.linux=true;options.gpt=false}
            }
            options.label="WINSETUP";message=u.lastPathComponent+" · "+sizeText(n);status="";fraction=nil;elapsed="";log+=message+"\n";render()
        }catch {alert(error.localizedDescription)}
    }
    func job(_ name:String,completion:(()->Void)?=nil,_ action:@escaping (@escaping Report)throws->String?) {
        busy=true;stopFlag=Progress(totalUnitCount:1);status=name;message=name;fraction=nil;elapsed="00:00:00";started=Date();log+=name+"\n";render()
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                let result=try action {s,p in
                    DispatchQueue.main.async {
                        if self.message != s && !s.hasPrefix("Downloading ·") {self.log+=s+"\n"}
                        self.message=s;self.status=s+(p.map{String(format:": %.1f%%",$0*100)} ?? "");self.fraction=p;self.update()
                        self.cancelButton?.isEnabled = !stopFlag.isCancelled && (s.hasPrefix("Downloading") || s.hasPrefix("Writing image") || s.hasPrefix("Verifying image") || s.hasPrefix("Windows PE ·") || s.contains("Computing") || s.contains("Copying") || s.contains("Decompressing") || s.contains("Inspecting"))
                    }
                }
                DispatchQueue.main.async {
                    self.busy=false;self.fraction=1;self.status="READY";self.message=name+" completed";self.log+=self.message+"\n";self.render();self.refresh()
                    completion?()
                    if let result {self.display("Checksums",result)}
                }
            }catch {
                DispatchQueue.main.async {
                    self.busy=false;self.fraction=nil;self.status=stopFlag.isCancelled ? "CANCELLED":"ERROR";self.message=error.localizedDescription;self.log+=self.message+"\n";self.render();self.alert(self.message);self.refresh()
                }
            }
        }
    }
    func hash(){guard let u=source else{return};let extra=includeSHA512;job("Computing checksums"){report in try digest(u,report,extra)}}
    func prepare(_ task:Deployment,_ d:Drive,_ o:inout Options,_ input:URL?,_ backup:URL?=nil)throws->Bool {
        guard d.block==512 else {throw Failure("Choose a drive with 512-byte logical sectors.")}
        if task == .portable && d.bytes<32_000_000_000 {throw Failure("Windows To Go needs a USB SSD of at least 32 GB.")}
        if task == .refs && d.removable {throw Failure("ReFS requires fixed media. Enable List USB Hard Drives and choose an external SSD or HDD.")}
        if task == .apply,let input {try requireFFU(input)}
        if let input {try isolatedLocation(input,d)}
        if task == .portable,let input {
            let list=try windowsEditions(input)
            let a=NSAlert();a.messageText="Windows To Go"
            a.informativeText="Choose an x64 edition. This experimental operation runs Windows PE from the selected ISO in an offline VM. Use only trusted installation media."
            let picker=NSPopUpButton(frame:NSRect(x:0,y:0,width:350,height:26))
            picker.addItems(withTitles:list.map{String($0.0)+" · "+$0.1})
            a.accessoryView=picker;a.addButton(withTitle:"Continue");a.addButton(withTitle:"Cancel")
            guard a.runModal() == .alertFirstButtonReturn,picker.indexOfSelectedItem>=0 else{return false}
            o.edition=list[picker.indexOfSelectedItem].0;o.peISO=input;o.lab=false
        } else {
            let p=NSOpenPanel();p.allowedContentTypes=[UTType(filenameExtension:"iso")!]
            p.message="Experimental "+task.rawValue+" runs offline in a virtual PC. Choose a trusted x64 Windows installer or WinPE ISO with "+(task == .refs ? "ReFS formatting support.":"DISM and FFU support.")
            guard p.runModal() == .OK,let iso=p.url?.resolvingSymlinksInPath() else {return false}
            try isolatedLocation(iso,d);o.peISO=iso
        }
        let minimum=neededFor(task,d.bytes,input)
        var folder=backup?.deletingLastPathComponent().resolvingSymlinksInPath() ?? fm.temporaryDirectory
        try isolatedLocation(folder,d)
        if backup==nil && (try? requireSpace(folder,minimum))==nil {
            let p=NSOpenPanel();p.canChooseFiles=false;p.canChooseDirectories=true;p.canCreateDirectories=true
            p.message="Choose a temporary APFS folder with at least "+sizeText(minimum+256*MiB)+" free on a separate drive. The temporary files are removed after deployment."
            guard p.runModal() == .OK,let u=p.url else {return false}
            folder=u.resolvingSymlinksInPath()
            try isolatedLocation(folder,d)
        }
        try requireSpace(folder,minimum)
        if try folder.resourceValues(forKeys:[.volumeIsInternalKey]).volumeIsInternal != true {
            let meta=try disk(folder.resourceValues(forKeys:[.volumeURLKey]).volume?.path ?? folder.path)
            guard (meta["FilesystemType"] as? String)?.lowercased()=="apfs" else {throw Failure("Choose a separate APFS volume for temporary disk images.")}
        }
        o.workVolume=folder
        return true
    }
    func save(){
        guard let d=device else{return}
        let p=NSSavePanel();p.nameFieldStringValue=d.name+".img";p.message="Choose .img, .vhd, .vhdx or .ffu. The device will be temporarily unmounted for reading."
        guard p.runModal() == .OK,let u=p.url else{return}
        if u.pathExtension.lowercased()=="ffu" {
            var o=Options()
            do {
                guard !fm.fileExists(atPath:u.path) else {throw Failure("Choose a new backup filename.")}
                guard try prepare(.capture,d,&o,nil,u),let volume=o.workVolume else {return}
                let config=o
                job("Capturing FFU"){report in
                    let temp=volume.appendingPathComponent(UUID().uuidString)
                    try fm.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                    defer {try? fm.removeItem(at:temp)}
                    _=try deploy(d,.capture,config,nil,temp,report,u)
                    return nil
                }
            } catch {alert(error.localizedDescription)}
        } else {job("Creating backup"){report in report("Saving raw device image…",nil);try saveBackup(d,u,report);return nil}}
    }
    func start(){
        guard let d=device else{return}
        var prepared=options
        let u=options.mode == .iso ? source:nil
        do {
            try prepared.validate()
            if let task=prepared.deployment,try !prepare(task,d,&prepared,u) {return}
        }catch {alert(error.localizedDescription);return}
        let o=prepared
        let a=NSAlert();a.alertStyle = .critical;a.messageText="Erase all partitions on \(d.title)?"
        let selected=o.mode == .none ? "Non bootable · "+o.fs : o.mode == .dos ? "FreeDOS" : o.mode == .msdos ? "MS-DOS" : (u?.lastPathComponent ?? "")+(o.windows ? " · Windows "+o.fs : o.linux ? (o.persist ? " · Linux with persistence":" · Linux ISO") : " · DD mode")
        let mode=o.deployment.map{$0.rawValue+" · "+(u?.lastPathComponent ?? o.label)} ?? selected
        a.informativeText="\(mode)\n\nAll data on this \(d.removable ? "USB drive" : "EXTERNAL HARD DRIVE") will be destroyed. Type \(d.id) to continue. Keep the drive plugged in until completion."
        if o.scan && o.passes==5 {a.informativeText+="\nFull capacity test will overwrite every sector before writing."}
        if o.mode == .iso && o.windows,let custom=o.custom {a.informativeText+="\nSetup will use "+custom.lastPathComponent}
        let field=NSTextField(frame:NSRect(x:0,y:0,width:260,height:24));field.placeholderString=d.id;a.accessoryView=field;a.window.initialFirstResponder=field
        a.addButton(withTitle:"Cancel");a.addButton(withTitle:"Erase and write")
        guard a.runModal() == .alertSecondButtonReturn else{return}
        guard field.stringValue==d.id else {alert("Device identifier did not match. Nothing was written.");return}
        log+="\(mode) → \(d.title)\n"
        job("USB creation"){report in try execute(d,u,o,report);return nil}
    }
}
@main struct RufusMac {
    static func main(){
        let app=NSApplication.shared,delegate=Interface()
        app.setActivationPolicy(.regular);app.delegate=delegate
        withExtendedLifetime(delegate){app.run()}
    }
}
