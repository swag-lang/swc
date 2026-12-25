using Gui, Core

// The keyboard commands of the library grid: they move the selection through it, open, delete and
// rate the chosen captures, and reach the search field.
struct ActionLibSel {}

impl ActionLibSel
{
    const Left        = "capture.library.selection.left"
    const Right       = "capture.library.selection.right"
    const Up          = "capture.library.selection.up"
    const Down        = "capture.library.selection.down"
    const Home        = "capture.library.selection.home"
    const End         = "capture.library.selection.end"
    const Open        = "capture.library.selection.open"
    const RevealImage = "capture.library.selection.revealImage"
    const Export      = "capture.library.selection.export"
    const EditTags    = "capture.library.selection.editTags"
    const Favorite    = "capture.library.selection.favorite"
    const Move        = "capture.library.selection.move"
    const Delete      = "capture.library.selection.delete"
    const Search      = "capture.library.selection.search"
    const Rate0       = "capture.library.selection.rate0"
    const Rate1       = "capture.library.selection.rate1"
    const Rate2       = "capture.library.selection.rate2"
    const Rate3       = "capture.library.selection.rate3"
    const Rate4       = "capture.library.selection.rate4"
    const Rate5       = "capture.library.selection.rate5"
}

const RatingCommandIds = [ActionLibSel.Rate0, ActionLibSel.Rate1, ActionLibSel.Rate2,
                          ActionLibSel.Rate3, ActionLibSel.Rate4, ActionLibSel.Rate5]

impl IActionUI for ActionLibSel
{
    mtd impl accept(cxt: ActionContext)->bool => acceptsCommandFamily(cxt.id, "capture.library.selection.") and libraryWndOf(cxt) != null

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        if cxt.id == .Delete
        {
            evt.updatedFields |= .RenderingHint
            evt.renderingHint |= .Critical
        }

        let libWnd = unwrap libraryWndOf(cxt)
        let view   = libWnd.view
        let item   = view.focusItem < view.items.count ? view.items[view.focusItem] : null
        let texts  = appStrings()
        let theme  = libWnd.theme()

        switch cxt.id
        {
        // The arrows start a walk on the first capture when none is chosen.
        case .Left, .Up, .Right, .Down, .Home, .End:
            switch cxt.id
            {
            case .Left:  evt.name = texts.act_LibraryPrevious
            case .Right: evt.name = texts.act_LibraryNext
            case .Up:    evt.name = texts.act_LibraryAbove
            case .Down:  evt.name = texts.act_LibraryBelow
            case .Home:  evt.name = texts.act_LibraryFirst
            case .End:   evt.name = texts.act_LibraryLast
            }

            evt.updatedFields |= .Name | .Disabled
            evt.disabled      = view.items.isEmpty()

        case .Open:
            evt.name     = texts.act_OpenSelected
            evt.icon     = theme.icon(.OpenFile)
            evt.disabled = libWnd.trashMode or not item or (item.kind != .Image and not item.capture)

        case .RevealImage:
            evt.name     = texts.act_LocateImage
            evt.icon     = theme.icon(.OpenExternal)
            evt.disabled = libWnd.trashMode or not item or item.kind != .Image

        case .Export, .EditTags, .Favorite:
            evt.disabled = libWnd.trashMode or not item or item.kind == .Image
            switch cxt.id
            {
            case .Export:
                evt.name     = texts.act_ExportSelected
                evt.icon     = theme.icon(.Export)
                evt.disabled = evt.disabled or libWnd.exporting

            case .EditTags:
                evt.name = texts.act_EditTags
                evt.icon = theme.icon(.Edit)

            case .Favorite:
                evt.name = texts.act_FavoriteCapture
                evt.icon = theme.icon(.Star)
                evt.updatedFields.add(.Checked)
                evt.checked = item and item.capture and item.capture.favorite
            }

        case .Move:
            evt.name     = texts.act_MoveSelected
            evt.icon     = theme.icon(.ExploreFolder)
            evt.disabled = libWnd.trashMode or not libWnd.hasSelected()

        case .Search:
            evt.name = texts.act_SearchLibrary
            evt.icon = theme.icon(.Search)

        case .Delete:
            evt.updatedFields |= .Name | .Disabled
            evt.name          = texts.act_DeleteCapture
            evt.disabled      = not libWnd.hasSelected()

        case .Rate0, .Rate1, .Rate2, .Rate3, .Rate4, .Rate5:
            evt.updatedFields |= .Name | .Disabled
            evt.disabled      = libWnd.trashMode or not item or item.kind == .Image or not libWnd.hasSelected()
            for id, rating in RatingCommandIds where id == cxt.id
            {
                evt.name = ratingLabel(cast(u8, rating))
            }
        }

        if evt.icon.isValid()
        {
            evt.updatedFields |= .Name | .Icon | .Disabled
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let libWnd = unwrap libraryWndOf(cxt)

        switch cxt.id
        {
        case .Left:
            libWnd.moveSelLeft()

        case .Up:
            libWnd.moveSelTop()

        case .Right:
            libWnd.moveSelRight()

        case .Down:
            libWnd.moveSelBottom()

        case .Home:
            libWnd.moveSelHome()

        case .End:
            libWnd.moveSelEnd()

        case .Open:
            libWnd.view.openItem(libWnd.view.items[libWnd.view.focusItem])

        case .RevealImage:
            discard Env.showInFileExplorer(libWnd.view.items[libWnd.view.focusItem].fi.fullName)

        case .Export:
            libWnd.exportSelected()

        case .EditTags:
            libWnd.editSelectedTags()

        case .Favorite:
            libWnd.toggleSelectedFavorite()

        case .Move:
            libWnd.moveSelected()

        // Delete sends the captures to the recycle bin, and erases them from there for good.
        case .Delete:
            libWnd.sendCommandEvent(libWnd.trashMode ? ActionLibTrash.DeleteForever : ActionFile.DeleteCapture)

        case .Search:
            libWnd.searchEdit.setFocus()

        case .Rate0, .Rate1, .Rate2, .Rate3, .Rate4, .Rate5:
            for id, rating in RatingCommandIds where id == cxt.id
            {
                libWnd.rateSelected(cast(u8, rating))
            }
        }

        return true
    }
}
