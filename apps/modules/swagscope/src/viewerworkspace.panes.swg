#global internal

using Core, Gui

// The forms a pane takes: a tree of places, the listing of one folder, or a file being read.
enum PaneForm
{
    Tree
    Folder
    File
}

// Where a new pane goes, beside the current one.
enum PaneSide
{
    Left
    Right
}

// Where an opened place lands.
enum PanePlacement
{
    Here
    Left
    Right
    Below
    Tab
}

namespace PaneCommands
{
    const SetKind = "scope.pane.setKind"
    const Add     = "scope.pane.add"
    const Follow  = "scope.pane.follow"
    const Open    = "scope.pane.open"
    const All     = [SetKind, Add, Follow, Open]
}

struct PaneKindOptions
{
    #[CommandLine.ArgParams(help: "Form of the pane: Tree, Folder or File.")]
    kind: PaneForm
}

struct PaneAddOptions
{
    #[CommandLine.ArgParams(help: "Side of the current pane: Left or Right.")]
    side: PaneSide
    #[CommandLine.ArgParams(help: "Form of the new pane: Tree, Folder or File.")]
    kind: PaneForm
}

struct PaneFollowOptions
{
    #[CommandLine.ArgParams(help: "Number of the pane to follow, from 1 and left to right; 0 follows nothing.")]
    source: u64
}

struct PaneOpenOptions
{
    #[CommandLine.ArgParams(help: "File or folder to open.")]
    path: String
    #[CommandLine.ArgParams(help: "Here, Left, Right, Below or Tab.")]
    placement: PanePlacement
    #[CommandLine.ArgParams(help: "Number of the pane to link the new one with, from 1 and left to right; 0 links nothing.")]
    source: u64
}

impl ViewerWindow
{
    mtd paneForm()->PaneForm
    {
        if not .isExploring()
        {
            return .File
        }

        return .explorer!.treeMode ? .Tree : .Folder
    }

    // The folder a pane reads: the listing of a browsing pane, or else the folder of its file.
    mtd paneFolder()->String
    {
        if .isExploring()
        {
            let explorer = unwrap .explorer
            if explorer.showingPlaces()
            {
                return {}
            }

            return String.from(explorer.listing.path.isEmpty() ? explorer.requested : explorer.listing.path)
        }

        if not .cardFolder.isEmpty()
        {
            return .cardFolder
        }

        let path = .currentFile.isEmpty() ? .desiredFile() : .logicalFile()
        return String.from(Path.directoryName(path) orelse "")
    }

    // The file a browsing pane has chosen, or the file a reading pane shows.
    mtd paneFile()->String
    {
        if not .isExploring()
        {
            return String.from(.currentFile.isEmpty() ? .desiredFile() : .logicalFile())
        }

        let explorer = unwrap .explorer
        if explorer.listing.isArchive
        {
            return {}
        }

        if explorer.treeMode
        {
            return explorer.treeFile
        }

        let selected = explorer.selected
        if selected >= explorer.entries.count or explorer.entries[selected].directory
        {
            return {}
        }

        return String.from(explorer.entries[selected].path)
    }
}

impl ViewerWorkspace
{
    mtd canSetPaneForm(document: *ViewerWindow, form: PaneForm)->bool
    {
        if document.paneForm() == form
        {
            return true
        }

        switch form
        {
        case .File:   return not document.paneFile().isEmpty() or not document.paneFolder().isEmpty()
        case .Folder: return true
        case .Tree:   return true
        }
    }

    // Changes what a pane looks like, keeping its place, its choice and its links.
    mtd setPaneForm(document: *ViewerWindow, form: PaneForm)->bool
    {
        if not .canSetPaneForm(document, form)
        {
            return false
        }

        let current = document.paneForm()
        if current == form
        {
            return true
        }

        .adoptExplorerTab()
        switch form
        {
        case .File:
            let path = document.paneFile()
            if path.isEmpty()
            {
                discard document.showFolderCard(document.paneFolder())
            }
            else
            {
                document.queueFile(path, restoreResume: true)
            }

        case .Folder:
            var chosen = document.paneFile()
            if current == .Tree
            {
                (unwrap document.explorer).changeView(func(explorer)
                {
                    let file = explorer.window.paneFile()
                    explorer.setTreeMode(false)
                    if not file.isEmpty()
                    {
                        explorer.showFile(file)
                    }

                    catch explorer.window.saveState()
                })
            }
            else
            {
                let folder = document.paneFolder()
                var state  = ExplorerFolderState{path: folder, selected: chosen}
                document.openExplorer(folder, restore: state)
                (unwrap document.explorer).setTreeMode(false)
            }

        case .Tree:

            // The tree opens at the folder, with what was chosen in the pane still chosen.
            let chosen = document.paneFile()
            if current == .Folder
            {
                (unwrap document.explorer).changeView(func(explorer)
                {
                    explorer.treeFile = explorer.window.paneFile()
                    explorer.setTreeMode(true)
                    explorer.refreshFolderTreeSelection()
                    catch explorer.window.saveState()
                })
            }
            else
            {
                let folder = document.paneFolder()
                var state  = ExplorerFolderState{path: folder, selected: chosen}
                document.openExplorer(folder, restore: state)
                let explorer = unwrap document.explorer
                explorer.treeFile = chosen
                explorer.setTreeMode(true)
                explorer.refreshFolderTreeSelection()
            }
        }

        .showScene()
        catch .primary.saveState()
        return true
    }

    mtd canAddPane()->bool
    {
        let scene = .scene()
        return not scene or (scene.views.count < MaxViews and not scene.compared)
    }

    // Opens a pane beside the current one and links the two: a tree drives the listing next to
    // it, a listing drives what it sits beside, and two files stay apart.
    mtd addPane(side: PaneSide, form: PaneForm)->bool
    {
        if not .canAddPane()
        {
            return false
        }

        .adoptExplorerTab()
        let scene = .scene()
        if not scene or scene.views.isEmpty()
        {
            return false
        }

        .dismissVacancy()
        let source = unwrap scene.views[scene.active].document
        let folder = source.paneFolder()
        let chosen = source.paneFile()
        var view: SceneView
        switch form
        {
        case .File: view.path = chosen

        case .Folder, .Tree: view.explorerState = {path: folder}
            view.treeMode = form == .Tree
            if folder.isEmpty()
            {
                view.explorerHistory.push("")
            }
        }

        let origin = scene.active
        let index  = .insertPane(scene, side == .Left ? origin : origin + 1, #move view)
        let at     = index <= origin ? origin + 1 : origin

        // The tree drives the listing; in every other pair the browsing pane already there leads.
        let sourceBrowsing = source.isExploring()
        let added = unwrap scene.views[index].document
        if form == .Tree
        {
            if not scene.views[at].showsTree()
            {
                discard scene.followInstead(at, index)
            }
        }
        else if sourceBrowsing
        {
            if scene.followerOf(at, form == .Folder) == Swag.U64.Max
            {
                discard scene.follow(index, at)
            }
        }
        else if added.isExploring()
        {
            discard scene.follow(at, index)
        }

        if scene.hasLinks()
        {
            scene.linked         = true
            scene.links.explorer = true
        }

        .showScene()
        .selectView(index)
        catch .primary.saveState()
        return true
    }

    // Puts `view` at `index` of the tab, in the cell of that rank, and gives it its window.
    private mtd insertPane(scene: *ViewerScene, index: u64, view: #move SceneView)->u64
    {
        scene.packCells()
        let at = Math.min(index, scene.views.count)
        if scene.links.leader >= at and scene.links.leader < scene.views.count
        {
            scene.links.leader += 1
        }

        if scene.links.solo >= at and scene.links.solo < scene.views.count
        {
            scene.links.solo += 1
        }

        if scene.active >= at
        {
            scene.active += 1
        }

        scene.views.insertAt(at, #move view)
        if scene.views.count == 2
        {
            scene.layout = .SideBySide
        }
        else if scene.views.count == 3
        {
            scene.layout = .Columns3
        }
        else
        {
            scene.layout = .Auto
        }

        scene.maximized = false
        ViewerWorkspace.attachDocument(me, ref scene.views[at], remember: false)
        return at
    }

    // Makes the pane of `document` follow the pane in cell `number`, counted from 1; 0 cuts it.
    mtd followPane(document: *ViewerWindow, number: u64)->bool
    {
        let scene = .scene()
        if not scene or scene.compared
        {
            return false
        }

        let index = scene.viewIndex(document)
        if index == Swag.U64.Max
        {
            return false
        }

        var source = Swag.U64.Max
        if number
        {
            source = number <= scene.cellCount() ? scene.viewInCell(number - 1) : Swag.U64.Max
            if source == Swag.U64.Max or not scene.canDrive(source, index)
            {
                return false
            }
        }

        if not scene.followInstead(index, source)
        {
            return false
        }

        if number
        {
            scene.linked         = true
            scene.links.explorer = true
        }

        .showScene()
        catch .primary.saveState()
        return true
    }

    // Links the pane at `index` with the pane its content came from: a browsing pane drives what
    // was opened from it, and a new listing drives the reader it came from. A link that is already
    // there wins, since a pane shows its choices in one listing and one reader.
    mtd linkOpenedPane(scene: *ViewerScene, source: *ViewerWindow, index: u64)
    {
        let from = scene.viewIndex(source)
        if from == Swag.U64.Max or from == index or scene.compared
        {
            return
        }

        let listing = scene.views[index].isBrowsing()
        var linked  = false
        if source.isExploring()
        {
            if not .drivesPane(scene, from, listing)
            {
                linked = scene.follow(index, from)
            }
        }
        else if listing and scene.sourceOf(from) == Swag.U64.Max
        {
            linked = scene.follow(from, index)
        }

        if linked
        {
            scene.linked         = true
            scene.links.explorer = true
        }
    }

    // Opens a file or a folder where `placement` says. `source` numbers the pane to link a new pane
    // with, from 1; 0 links nothing.
    mtd openPane(path: string, placement: PanePlacement, source: u64 = 0)->bool
    {
        if path.count == 0
        {
            return false
        }

        let folder = Directory.exists(path)
        if placement == .Tab or not .scene()
        {
            .openDocument(path, newTab: placement == .Tab)
            return true
        }

        let scene = unwrap .scene()
        if scene.views.isEmpty()
        {
            .openDocument(path)
            return true
        }

        if placement == .Here
        {
            .replaceDocument(scene.active, path)
            return true
        }

        if not .canAddPane()
        {
            return false
        }

        // The cells are packed when the pane goes in, so hold the source by its window.
        let from   = source ? scene.viewInCell(source - 1) : Swag.U64.Max
        let origin = from == Swag.U64.Max ? null : scene.views[from].document

        .dismissVacancy()
        var view: SceneView
        if folder
        {
            view.explorerState = {path: path}
        }
        else
        {
            view.path = path
        }

        let index = .insertPane(scene, placement == .Left ? scene.active : scene.active + 1, #move view)
        if placement == .Below and scene.views.count == 2
        {
            scene.layout = .Stacked
        }

        if origin
        {
            .linkOpenedPane(scene, origin, index)
        }

        .showScene()
        .selectView(index)
        catch .primary.saveState()
        return true
    }
}
