#global private

using Swag, Core

// A folded section keeps its rows, their branches and the selection, out of view.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 400)
    defer host.shutdown()

    let list    = ListCtrl.createSimple(ref host.root, {0, 0, 220, 380})
    let pinned  = list.createSectionHeading("Pinned")
    let music   = list.createLine("Music")
    let drives  = list.createSectionHeading("Drives")
    let data    = list.createLine("Data")
    let archive = list.createLine("Archive", parentLine: data)
    list.computeLayout()
    list.expand(data)
    list.selectLine(4)
    host.root.applyLayout()

    var pressed: u32
    drives.sectionFold     = .Open
    list.sigSectionPressed += func|ref pressed, drives|(_, heading)
    {
        pressed += 1
        heading.sectionFold = heading.sectionFold == .Open ? .Folded : .Open
        Swag.require(heading == drives)
    }

    // The heading that never folds says nothing.
    let roots = [pinned, music, drives, data]
    let view  = list.listView.surfaceRect()
    let left  = view.x + 20
    host.click({left, view.y + list.lineHeight() * 0.5})
    Swag.require(pressed == 0)
    host.click({left, view.y + list.lineHeight() * 2.5})
    list.updateRootLines(roots)
    Swag.require(pressed == 1 and list.lineCount() == 3 and not list.selectedLine())

    host.click({left, view.y + list.lineHeight() * 2.5})
    list.updateRootLines(roots)
    Swag.require(list.lineCount() == 5 and list.selectedLine() == archive and data.expanded)

    // Collapsing everything reaches a folded section too.
    drives.sectionFold = .Folded
    list.updateRootLines(roots)
    list.collapseAll()
    Swag.require(not data.expanded)
}
