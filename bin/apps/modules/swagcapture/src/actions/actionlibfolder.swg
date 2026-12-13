using Gui

// Opens library folders and chooses the folder where captures are kept.
struct ActionLibFolder {}

impl ActionLibFolder
{
    const Root       = "capture.library.root"
    const Browse     = "capture.library.browse"
    const Choose     = "capture.library.choose"
    const UseDefault = "capture.library.default"
    const Open       = "capture.library.openFolder"
}

impl IActionUI for ActionLibFolder
{
    mtd impl accept(cxt: ActionContext)->bool => cxt.id == .Root or
                                                 cxt.id == .Browse or
                                                 cxt.id == .Choose or
                                                 cxt.id == .UseDefault or
                                                 cxt.id == .Open

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let library = assume cast(*LibraryWnd, cxt.wnd)
        let texts   = appStrings()
        let theme   = library.theme()
        switch cxt.id
        {
        case .Root, .Open:
            evt.name = texts.act_OpenLibraryFolder
            evt.icon = library.commandFolderIcon()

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
        let library = assume cast(*LibraryWnd, cxt.wnd)
        let argument = cxt.arguments.count == 1 ? cxt.arguments[0] : ""
        switch cxt.id
        {
        case .Root:
            library.navigateFolder(Library.getFolder())

        case .Browse:
            library.chooseFolder(false)

        case .Choose:
            library.chooseFolder(true)

        case .UseDefault:
            library.setLibraryFolder("")

        case .Open:
            if argument.count and Directory.exists(argument)
            {
                library.navigateFolder(argument)
            }
        }

        return true
    }
}
