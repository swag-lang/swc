using Core, Gui

// Opens library folders and chooses the folder where captures are kept.
struct ActionLibFolder {}

impl ActionLibFolder
{
    const Menu       = "capture.library.folderMenu"
    const Root       = "capture.library.root"
    const Browse     = "capture.library.browse"
    const Choose     = "capture.library.choose"
    const UseDefault = "capture.library.default"
    const Open       = "capture.library.openFolder"
}

struct LibraryFolderOptions
{
    path: String
}

impl IActionUI for ActionLibFolder
{
    mtd impl accept(cxt: ActionContext)->bool
    {
        return libraryWndOf(cxt) and Slice.contains([Menu, Root, Browse, Choose, UseDefault, Open], cxt.id)
    }

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let library = unwrap libraryWndOf(cxt)
        let texts   = appStrings()
        let theme   = library.theme()
        switch cxt.id
        {
        case .Menu:
            evt.name = texts.ui_BarFolders
            evt.icon = library.commandFolderIcon()

        case .Root, .Open:
            evt.name = texts.act_OpenLibraryFolder
            evt.icon = library.commandFolderIcon()
            if cxt.id == ActionLibFolder.Open
            {
                evt.help             = "Browse the given folder in the capture library."
                evt.argumentHelp     = "Use path: with the absolute path of an existing directory."
                evt.argumentType     = #typeof(LibraryFolderOptions)
                evt.argumentRequired = true
            }

        case .Browse:
            evt.name = texts.act_BrowseFolder
            evt.icon = theme.icon(.ExploreFolder)

        case .Choose:
            evt.name = texts.act_ChooseLibraryFolder
            evt.icon = library.commandFolderIcon()

        case .UseDefault:
            evt.name = texts.act_UseDefaultLibrary
            evt.icon = theme.icon(.Undo)
        }

        evt.updatedFields |= .Name | .Icon
        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let library = unwrap libraryWndOf(cxt)
        switch cxt.id
        {
        case .Menu:
            library.showFolderMenu(library.folderBtn)

        case .Root:
            library.navigateFolder(Library.getFolder())

        case .Browse:
            library.chooseFolder(false)

        case .Choose:
            library.chooseFolder(true)

        case .UseDefault:
            library.setLibraryFolder("")

        case .Open:
            var options: LibraryFolderOptions
            if cxt.arguments.count == 1 and not Commands.isNamed(#typeof(LibraryFolderOptions), cxt.arguments[0])
            {
                options.path = cxt.arguments[0]
            }
            else
            {
                discard catch Commands.parse(ref options, cxt.arguments) { return true; }
            }

            if not options.path.isEmpty() and Directory.exists(options.path)
            {
                library.navigateFolder(options.path)
            }
        }

        return true
    }
}
