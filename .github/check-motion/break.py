# Breaks the build copy on purpose, never the working copy.
import sys
import os; root=os.getcwd()+'/macOS/Sources/LoonBrowser/'
def r(f,a,b,n=1):
    p=root+f; s=open(p).read(); assert s.count(a)==n,(f,a,s.count(a)); open(p,'w').write(s.replace(a,b))
k=sys.argv[1]
if k=="M1":
    r("SidebarListMotion.swift","    private func slide(_ view: NSView, by offset: CGVector) {\n","    private func slide(_ view: NSView, by offset: CGVector) {\n        view.setFrameOrigin(NSPoint(x: view.frame.minX, y: view.frame.minY + offset.dy))\n")
    r("SidebarListMotion.swift","        layer.mask = shown\n","")
    r("SidebarListMotion.swift","            outline.layer?.addSublayer(picture)\n","")
if k=="M2":
    r("Motion.swift","slideDuration: TimeInterval = 0.22","slideDuration: TimeInterval = 0.3")
    r("Motion.swift","fadeDuration: TimeInterval = 0.12","fadeDuration: TimeInterval = 0.2")
    r("Motion.swift","guard let layer = parent.layer else { return }\n        let drawn","guard let layer = parent.layer, drawn(layer) else { return }\n        let drawn")
    r("Motion.swift","    /// What a leaving picture's layer is named","    private static func drawn(_ layer: CALayer) -> Bool { layer.name == \"never\" }\n    /// What a leaving picture's layer is named")
    r("Motion.swift","return window.isVisible && !NSApp.isHidden && !view.isHiddenOrHasHiddenAncestor","return window.frame.width > 0")
    r("ContentViewController.swift","if isDrawn, Motion.plays(in: webContainer)","if isDrawn, webContainer.isHidden")
    r("ContentViewController.swift",'forKey: "glide")','forKey: nil)')
    r("FileLibrary.swift","browser.sidebarSlide.narrowFromLibrary()","finishLeaving()")
if k=="M3":
    r("FileLibrary.swift","        Motion.crossfade(view)\n","")
    r("Motion.swift","static var reduced: Bool { reducedOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }","static var reduced: Bool { false }")
    r("SidebarListMotion.swift","guard !Motion.reduced, abs(offset.dx) > 0.5","guard layer.name == \"never\", abs(offset.dx) > 0.5")
if k=="M4":
    r("SitePanel.swift","        ignoresMouseEvents = true\n","")
    r("SitePanel.swift","        if wasKey { parent.makeKey() }\n","")
    r("SitePanel.swift","        Motion.after(Motion.fadeDuration, end)","        end()")
    r("ContentViewController.swift","Motion.set(promptBar, hidden: false)","promptBar.isHidden = false")
    r("ContentViewController.swift","Motion.set(promptBar, hidden: true)","promptBar.isHidden = true")
    r("RowNote.swift","                plate()\n","")
