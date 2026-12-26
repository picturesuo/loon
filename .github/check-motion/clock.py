import os; root=os.getcwd()+'/macOS/Sources/LoonBrowser/'
def r(f,a,b,n=1):
    p=root+f; s=open(p).read(); assert s.count(a)==n,(f,a,s.count(a)); open(p,'w').write(s.replace(a,b))
f='SidebarListMotion.swift'
r(f,'guard let root = sidebar.contentView, Motion.plays(in: root) else { return nil }\n        self.sidebar = sidebar','MotionClock.start(); guard !MotionClock.off, let root = sidebar.contentView, Motion.plays(in: root) else { return nil }\n        self.sidebar = sidebar')
r(f,'        for tile in grid.tiles {\n            if !staysTile','        MotionClock.mark("1 note rows")\n        for tile in grid.tiles {\n            if !staysTile')
r(f,'        if let dropped {\n            for (index, id)','        MotionClock.mark("2 note tiles")\n        if let dropped {\n            for (index, id)')
r(f,'        root.layoutSubtreeIfNeeded()\n        CATransaction.begin()','        MotionClock.start()\n        root.layoutSubtreeIfNeeded()\n        MotionClock.mark("3 layout")\n        CATransaction.begin()')
r(f,'        for way in ways { settle(','        MotionClock.mark("4 ways")\n        for way in ways { settle(')
r(f,'        // Rows are see-through, so the words of two','        MotionClock.mark("5 settle rows")\n        // Rows are see-through, so the words of two')
r(f,'        for way in ways where way.old == nil {','        MotionClock.mark("6 pictures")\n        for way in ways where way.old == nil {')
r(f,'        // A row pushed past the edge is still seen','        MotionClock.mark("7 wipes in")\n        // A row pushed past the edge is still seen')
r(f,'        let line = sidebar.favoritesGrid.tiles.map','        MotionClock.mark("8 passing")\n        defer { MotionClock.mark("9 tiles") }\n        let line = sidebar.favoritesGrid.tiles.map')
