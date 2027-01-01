import AppKit

// Keep file history local, separate from portable project content and crash recovery.
final class RecentProjects {
    static let limit=10
    static let menuTitle="最近打开的文件"
    static func isModel(_ url:URL)->Bool {
        url.isFileURL && !url.hasDirectoryPath && url.pathExtension.lowercased()=="gguf"
    }
    private static func accepts(_ url:URL)->Bool {MSMArchive.accepts(url) || isModel(url)}
    private let key="MSM.recentProjects.v1"
    private let preferences:UserDefaults?
    private var transient=[String]()
    private let directory:URL
    init(directory:URL,preferences:UserDefaults?) {
        self.preferences=preferences
        self.directory=directory.standardizedFileURL
    }
    var recovery:URL? {Studio.recentURL(in:directory)}
    var files:[URL] {
        let paths=preferences?.stringArray(forKey:key) ?? transient
        let urls=paths.lazy.filter{$0.hasPrefix("/")}.map{URL(fileURLWithPath:$0,isDirectory:false)}
        return Array(urls.filter(Self.accepts).prefix(Self.limit))
    }
    var projects:[URL] {files.filter(MSMArchive.accepts)}
    func record(_ file:URL) {
        guard Self.accepts(file) else{return}
        let url=file.standardizedFileURL
        if url.deletingLastPathComponent().path==directory.path &&
            ["最近画布.msm","最近画布.json"].contains(url.lastPathComponent){return}
        if url.path.hasPrefix(directory.appendingPathComponent("CLI Backups").path+"/"){return}
        if url.path.hasPrefix(Bundle.main.bundleURL.path+"/Contents/Resources/Examples/"){return}
        let paths=[url.path]+files.map(\.path).filter{$0 != url.path}
        let latest=Array(paths.prefix(Self.limit))
        if let preferences{preferences.set(latest,forKey:key)}else{transient=latest}
    }
    func clear() {
        transient=[]
        preferences?.removeObject(forKey:key)
    }
    static func directoryTitle(_ url:URL)->String {
        (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }
}

extension Studio {
    // Only the model inspector's successful read callback may promote a model.
    func recordOpenedModel(_ file:URL) {
        guard RecentProjects.isModel(file) else{return}
        recents.record(file)
        welcome?.panel.reload()
    }
    func recentMenu(_ menu:NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems=false
        let urls=recents.files
        if urls.isEmpty {
            menu.addItem(withTitle:"暂无最近文件",action:nil,keyEquivalent:"").isEnabled=false
        }
        for url in urls {
            var title=url.lastPathComponent
            if urls.contains(where:{$0 != url && $0.lastPathComponent==url.lastPathComponent}) {
                title+="  —  "+RecentProjects.directoryTitle(url)
            }
            let item=MenuItem(title){[weak self] in self?.receiveArchives([url])}
            if url.pathExtension.lowercased()=="msm" {item.image=ProjectDocument.image(16)}
            else{item.useSymbol(RecentProjects.isModel(url) ? "square.3.layers.3d":"doc")}
            item.toolTip=url.path
            menu.addItem(item)
        }
        addRecoveryItems(to:menu)
        menu.addItem(.separator())
        let clear=MenuItem("清除菜单"){[weak self] in
            self?.recents.clear()
            self?.welcome?.panel.reload()
        }
        clear.isEnabled = !urls.isEmpty
        menu.addItem(clear)
    }
    func presentChooserIfNeeded(){
        guard let welcome,root.modelView==nil else{return}
        if welcome.superview == nil {
            welcome.frame=root.bounds
            root.addSubview(welcome,positioned:.above,relativeTo:nil)
        }
        if window.isMiniaturized {window.deminiaturize(nil)}
        window.makeFirstResponder(welcome.panel)
        window.presentStudioWindow()
    }
    func completeChoice(){
        guard let chooser=welcome else{return}
        welcome=nil
        chooser.removeFromSuperview()
        didChooseProject?()
        didChooseProject=nil
        window.makeFirstResponder(canvas)
        if !window.isVisible {window.presentStudioWindow()}
    }
}
