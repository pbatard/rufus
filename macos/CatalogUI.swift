import UniformTypeIdentifiers
import AppKit
import WebKit

@MainActor final class PublisherPage:NSObject,WKNavigationDelegate {
    let page:URL,product:String,sku:String
    let browser:WKWebView
    var result:URL?
    let panel=NSAlert()
    init(_ page:URL,_ product:String,_ sku:String){
        self.page=page;self.product=product;self.sku=sku
        let config=WKWebViewConfiguration();config.websiteDataStore = .nonPersistent()
        browser=WKWebView(frame:NSRect(x:0,y:0,width:720,height:400),configuration:config)
        super.init()
        browser.navigationDelegate=self
    }
    func present(_ name:String,_ parent:NSWindow,_ selected:@escaping(URL)->Void) {
        panel.messageText="Microsoft · "+name
        panel.informativeText="Confirm your edition and language on Microsoft’s site. Choose the ISO link to save it in Rufus. Availability depends on Microsoft."
        panel.accessoryView=browser
        panel.addButton(withTitle:"Close");panel.addButton(withTitle:"Open in Browser")
        panel.beginSheetModal(for:parent){ [self] response in
            browser.stopLoading()
            if response == .alertSecondButtonReturn {NSWorkspace.shared.open(page)}
            if let result {DispatchQueue.main.async {selected(result)}}
        }
        browser.load(URLRequest(url:page))
    }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error){
        if result==nil {webView.loadHTMLString("<h2>Unable to load Microsoft. Choose Open in Browser to continue.</h2>",baseURL:page)}
    }
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){
        guard let u=action.request.url else {decisionHandler(.cancel);return}
        if microsoftISO(u),action.navigationType == .linkActivated || action.targetFrame?.isMainFrame==true {
            decisionHandler(.cancel);result=u
            panel.window.sheetParent?.endSheet(panel.window,returnCode:.alertFirstButtonReturn)
            return
        }
        if action.targetFrame?.isMainFrame==true && (u.scheme != "https" || u.host != "www.microsoft.com"){decisionHandler(.cancel);return}
        decisionHandler(.allow)
    }
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!){
        guard webView.url?.host=="www.microsoft.com",Int(product) != nil,Int(sku) != nil else{return}
        webView.evaluateJavaScript("""
        (() => {
          const edition=document.querySelector('#product-edition'), lang=document.querySelector('#product-languages');
          if(!edition)return;
          if([...edition.options].some(o=>o.value==='\(product)')){
            edition.value='\(product)';edition.dispatchEvent(new Event('change',{bubbles:true}));
          }
          edition.scrollIntoView({block:'center'});
          if(lang){
            const watcher=new MutationObserver(()=>{
              const match=[...lang.options].find(o=>o.value==='\(sku)' || o.value.split(/[^0-9]+/).includes('\(sku)'));
              if(match){watcher.disconnect();lang.value=match.value;lang.dispatchEvent(new Event('change',{bubbles:true}));lang.scrollIntoView({block:'center'});}
            });
            watcher.observe(lang,{childList:true,subtree:true});
          }
        })()
        """,completionHandler:nil)
    }
}
extension Interface {
    func choose(_ heading:String,_ text:String,_ names:[String],_ initial:Int=0)->Int? {
        guard !names.isEmpty else{return nil}
        let a=NSAlert();a.messageText=heading;a.informativeText=text
        let picker=NSPopUpButton(frame:NSRect(x:0,y:0,width:433,height:26))
        picker.addItems(withTitles:names);picker.selectItem(at:initial);a.accessoryView=picker
        a.addButton(withTitle:"Continue");a.addButton(withTitle:"Cancel")
        return a.runModal() == .alertFirstButtonReturn && picker.indexOfSelectedItem>=0 ? picker.indexOfSelectedItem:nil
    }
    func windowsCatalog(){
        do {
            let entries=try Edition.all()
            guard let i=choose("Download Windows ISO","Choose the release, edition and processor for the target PC. The catalog checks Microsoft for the current build.",entries.map{$0.title}) else{return}
            let edition=entries[i],session=UUID().uuidString
            var names=edition.languages,id=edition.id,checks=Set<String>(),live=false
            job("Checking Microsoft catalog",completion:{[weak self] in
                guard let self else{return}
                let keys=names.keys.sorted()
                guard let j=self.choose("Windows ISO language",edition.title+(live ? "\nMicrosoft’s current language list":"\nBundled list. Confirm availability with Microsoft."),keys,keys.firstIndex(of:"English (United States)") ?? 0),let sku=names[keys[j]] else{return}
                var urls=[(String,URL)]()
                self.job("Requesting ISO links",completion:{[weak self] in
                    guard let self else{return}
                    if urls.isEmpty {
                        DispatchQueue.main.async {
                        let page=PublisherPage(edition.url,id,sku)
                        page.present(keys[j],self.window){u in self.saveImage(u,checks:checks,iso:true)}
                        }
                    } else if let k=self.choose("Windows ISO architecture",keys[j],urls.map{$0.0}) {
                        self.saveImage(urls[k].1,checks:checks,iso:true)
                    }
                }) {_ in
                    urls=(try? edition.links(sku,session)) ?? []
                    return nil
                }
            }) { _ in
                if let data=try? metadata(edition.page) {
                    let html=String(decoding:data,as:UTF8.self)
                    if let current=edition.product(html) {
                        id=current
                        if !edition.title.contains("China"){checks=hashes(html)}
                    }
                }
                if let result=try? edition.live(id,session) {names=result;live=true}
                return nil
            }
        }catch{alert(error.localizedDescription)}
    }
    func shellCatalog(){
        var files=[ShellRelease.Image]()
        job("Checking UEFI Shell releases",completion:{[weak self] in
            guard let self,let i=self.choose("Download UEFI Shell","Select a multi-architecture ISO. RELEASE builds are intended for normal use.",files.map{$0.name}) else{return}
            let item=files[i]
            if let url=URL(string:item.browser_download_url){
                self.saveImage(url,expected:item.size,checks:hashes(item.digest ?? ""),iso:true,shell:true)
            }
        }) {_ in
            if let images=try? ShellRelease.images(metadata("https://api.github.com/repos/pbatard/UEFI-Shell/releases?per_page=100")) {files=images}
            else {files=try ShellRelease.images(asset("Shell.json"))}
            files.sort{a,b in a.name.components(separatedBy:"-").dropLast().elementsEqual(b.name.components(separatedBy:"-").dropLast()) ? a.name>b.name : a.name.compare(b.name,options:.numeric) == .orderedDescending}
            return nil
        }
    }
    func saveImage(_ link:URL,expected:Int64?=nil,checks:Set<String>=[],iso:Bool=false,shell:Bool=false){
        let panel=NSSavePanel();panel.nameFieldStringValue=link.lastPathComponent.isEmpty ? "installer.iso":link.lastPathComponent
        panel.message=checks.isEmpty ? "No automatic publisher checksum available. Verify the image before use.":"The download will be checked against publisher SHA-256 values."
        if iso {panel.allowedContentTypes=[.init(filenameExtension:"iso")!]}
        guard panel.runModal() == .OK,let out=panel.url else{return}
        let dir=out.deletingLastPathComponent().resolvingSymlinksInPath()
        let location=try? dir.resourceValues(forKeys:[.volumeIsInternalKey,.volumeIsLocalKey])
        let localISO=out.pathExtension.lowercased()=="iso" && location?.volumeIsLocal==true
        guard location?.volumeIsInternal==true || localISO,!fm.fileExists(atPath:out.path) else {alert("Choose a new local ISO filename, or use the internal disk for other formats.");return}
        if let d=device,localISO {
            do {try isolatedLocation(dir,d)}catch {alert(error.localizedDescription);return}
        }
        job("Downloading image",completion:{[weak self] in
            guard let self else{return}
            self.select(out)
            if iso && self.source==out {
                self.options.windows = !shell;self.options.linux=shell;self.options.gpt = !shell
                self.options.label=shell ? "UEFI_SHELL":"WINSETUP";self.render()
            }
        }) { report in
            let temp=dir.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            defer {try? fm.removeItem(at:temp)}
            let file=temp.appendingPathComponent("image")
            let limit=Int64(try dir.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0)-300*MiB
            try downloadImage(link,file,limit,expected,checks,iso,report)
            try fm.moveItem(at:file,to:out);return nil
        }
    }
    func downloads(_ row:CGFloat){
        popup(["Windows ISO catalog…","UEFI Shell catalog…","Windows 11 x64 ↗","Windows 11 Arm64 ↗","Windows 10 ↗","Windows Enterprise ↗","Windows Server ↗","Ubuntu ↗","Download from URL…"],"",265,row,190){[unowned self] i in
            if i==0 {windowsCatalog();return}
            if i==1 {shellCatalog();return}
            if i==8 {download();return}
            let urls=["https://www.microsoft.com/software-download/windows11","https://www.microsoft.com/software-download/windows11arm64","https://www.microsoft.com/software-download/windows10ISO","https://www.microsoft.com/evalcenter/evaluate-windows-11-enterprise","https://www.microsoft.com/evalcenter/evaluate-windows-server-2025","https://ubuntu.com/download/desktop"]
            NSWorkspace.shared.open(URL(string:urls[i-2])!)
        }
    }
}
