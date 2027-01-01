import AppKit

struct CanvasColors {
    // Archive IDs are independent of the label and menu order.
    private static let palette: [(id: String?, title: String, ink: NSColor?)] = [
        (nil,      "默认", nil),
        ("gray",   "灰色", color(0xa1a5ae)),
        ("purple", "紫色", color(0xb098e5)),
        ("blue",   "蓝色", color(0x80a9df)),
        ("cyan",   "青色", color(0x72c6c5)),
        ("green",  "绿色", color(0x91c58a)),
        ("yellow", "黄色", color(0xdcc67b)),
        ("orange", "橙色", color(0xe49c70)),
        ("pink",   "粉色", color(0xdb90b2))
    ]

    static func tint(_ id: String?) -> NSColor? {
        palette.first { $0.id == id }?.ink
    }

    static func isValid(_ id: String?) -> Bool {
        palette.contains { $0.id == id }
    }

    private static func swatch(_ ink: NSColor?) -> NSImage {
        NSImage(size: NSSize(width: 16, height: 16), flipped: true) { bounds in
            let disc = NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2))
            if let ink = ink {
                ink.setFill()
                disc.fill()
                C.white.withAlphaComponent(0.28).setStroke()
            } else {
                line(Pt(x: 4, y: 12), Pt(x: 12, y: 4), muted, 1.25)
                muted.setStroke()
            }
            disc.lineWidth = 1
            disc.stroke()
            return true
        }
    }

    static func menu(_ current: String?, change: @escaping (String?) -> Void) -> NSMenuItem {
        let parent = NSMenuItem(title: "颜色", action: nil, keyEquivalent: "")
        parent.useSymbol("paintpalette")
        let choices = NSMenu(title: parent.title)
        choices.autoenablesItems = false
        let selected = isValid(current) ? current : nil
        for choice in palette {
            let item = MenuItem(choice.title) { [weak choices] in
                for option in choices?.items ?? [] {
                    option.state = (option.representedObject as? String) == choice.id ? .on : .off
                }
                change(choice.id)
            }
            item.representedObject = choice.id
            item.image = swatch(choice.ink)
            item.state = selected == choice.id ? .on : .off
            choices.addItem(item)
        }
        parent.submenu = choices
        return parent
    }
}

extension Sheet {
    func tileInk(_ id:Int)->C? {
        CanvasColors.tint(at(id)?.tintID ?? group(for:id)?.tintID)
    }
}

extension Studio {
    func setTint(_ value:String?,tile id:Int) {
        guard CanvasColors.isValid(value),let t=sheet.at(id),t.tintID != value else{return}
        stop(); remember()
        sheet.edit(id){$0.tintID=value}
        refresh();autosave()
    }
    func setTint(_ value:String?,group id:Int) {
        guard CanvasColors.isValid(value),let i=sheet.groups?.firstIndex(where:{$0.id==id}),
              sheet.groups?[i].tintID != value else{return}
        stop(); remember()
        sheet.groups?[i].tintID=value
        refresh();autosave()
    }
}
