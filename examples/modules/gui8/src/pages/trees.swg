using Core, Gui, Pixel

func addSimpleTreeBranch(tree: *ListCtrl,
                         rootName: string,
                         rootIcon: ThemeIcons,
                         childCount: s32)->*ListLine
{
    let root = tree.createLine(rootName, app.theme.icon(rootIcon, 16))
    for i in childCount
    {
        let child = tree.createLine(Format.toString("node %.%", rootName, i + 1),
                                    sampleIcon(i),
                                    parentLine: root)
        for j in 3_s32
        {
            discard tree.createLine(Format.toString("leaf %.%.%", rootName, i + 1, j + 1),
                                    sampleIcon(j + i),
                                    parentLine: child)
        }
    }

    return root
}

func createTreesPage(parent: *Wnd)
{
    let layout = getPageLayout(parent)

    let left = createPanel(parent,
                           "Simple tree",
                           "A ListCtrl with child lines becomes a compact tree view.",
                           layout.left)
    let tree = ListCtrl.createSimple(left,
                                     Math.Rectangle{SideListInset, 92, layout.left.width - 2 * SideListInset, layout.left.height - 112})
    tree.setFrameForm(.Round)
    tree.frameFlags.add(.FocusBorder)
    tree.setSelectionMode(.Single)
    tree.setIconSize(16)
    let docs   = addSimpleTreeBranch(tree, "Documents", .OpenFile, 4)
    let assets = addSimpleTreeBranch(tree, "Assets", .Picker, 3)
    discard addSimpleTreeBranch(tree, "Build", .Options, 3)
    tree.expand(docs)
    tree.expand(assets)
    tree.computeLayout()

    let right = createPanel(parent,
                            "Tree table",
                            "Nested rows can still carry column data and sortable headers.",
                            layout.right)
    let table = ListCtrl.createMultiColumns(right,
                                            Math.Rectangle{SideListInset, 92, layout.right.width - 2 * SideListInset, layout.right.height - 112})
    table.setFrameForm(.Round)
    table.setSelectionMode(.Multi)
    table.setIconSize(16)
    table.setFirstColumnIconMargin(false)
    addListFlags(table)
    table.addColumn("Item", 150, app.theme.icon(.ChevronRight, 16))
    table.addColumn("State", 64)
    table.addColumn("Size", 57)
    table.addColumn("Owner", 72)
    for i in 5
    {
        let root = table.createLine(Format.toString("folder %", i + 1), sampleIcon(i))
        root.setItem(1, "open")
        root.setItem(2, Format.toString("% KB", 40 + i * 7))
        root.setItem(3, i % 2 == 0 ? "core" : "tools")
        for j in 4
        {
            let child = table.createLine(Format.toString("file %.%", i + 1, j + 1),
                                         sampleIcon(i + j),
                                         parentLine: root)
            child.setItem(1, j % 2 == 0 ? "ready" : "dirty")
            child.setItem(2, Format.toString("% KB", 12 + j * 3))
            child.setItem(3, j % 2 == 0 ? "api" : "ui")
            child.canCheck = true
        }

        if i < 3
        {
            table.expand(root)
        }
    }

    table.sort(0, false, true)
    table.computeLayout()

    let bottom = createPanel(parent,
                             "Collapsed branch states",
                             "Tree controls preserve expansion, selection and check state independently.",
                             layout.bottom)
    with let stateTree = ListCtrl.createSimple(bottom,
                                               Math.Rectangle{18, 76, layout.bottom.width - 36, layout.bottom.height - 94})
    {
        .setFrameForm(.Square)
        .setSelectionMode(.Multi)
        .setIconSize(16)
        .updateFlags(.ReserveExpandMargin)
    }

    let openRoot   = addSimpleTreeBranch(stateTree, "Expanded branch", .Plus, 2)
    let closedRoot = addSimpleTreeBranch(stateTree, "Collapsed branch", .Minimize, 2)
    stateTree.expand(openRoot)
    openRoot.canCheck   = true
    closedRoot.canCheck = true
    stateTree.setLineChecked(openRoot, notify: false)
    stateTree.computeLayout()
}
