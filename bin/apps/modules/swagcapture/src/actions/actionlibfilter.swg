using Gui

// The commands that filter the library by kind, favorite, rating, and linked-image state.
struct ActionLibFilter {}

impl ActionLibFilter
{
    newCmdId("Reset")
    newCmdId("Date")
    newCmdId("Application")
    newCmdId("Tag")
    newCmdId("AllItems")
    newCmdId("Captures")
    newCmdId("ScreenCaptures")
    newCmdId("ImportedCaptures")
    newCmdId("Images")
    newCmdId("Animations")
    newCmdId("FavoritesOnly")
    newCmdId("RatingAny")
    newCmdId("Rating1")
    newCmdId("Rating2")
    newCmdId("Rating3")
    newCmdId("Rating4")
    newCmdId("Rating5")
    newCmdId("UpToDateLinkedImage")
    newCmdId("LinkedImage")
    newCmdId("UnSavedLinkedImage")
    newCmdId("UnLinkedImage")
}

impl IActionUI for ActionLibFilter
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let libWnd = assume cast(*LibraryWnd, cxt.wnd)

        switch cxt.id
        {
        case .Date, .Application, .Tag:
            let texts = appStrings()
            switch cxt.id
            {
            case .Date:        evt.name = texts.lens_Dates
            case .Application: evt.name = texts.act_Application
            case .Tag:         evt.name = texts.act_Tags
            }

            evt.updatedFields |= .Name

        case .Reset:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Undo)
            evt.updatedFields |= .Name
            evt.name          = appStrings().act_ResetFilters

        case .AllItems, .Captures, .Animations, .ScreenCaptures, .ImportedCaptures, .Images:
            evt.updatedFields |= .Name | .Checked | .RenderingHint
            evt.renderingHint = .ExclusiveGroup
            switch cxt.id
            {
            case .AllItems:
                evt.updatedFields |= .Icon
                evt.icon          = cxt.wnd!.theme().icon(.Filter)
                evt.name          = appStrings().act_FilterAllItems
                evt.checked       = libWnd.contentFilter == .All

            case .Captures:
                evt.updatedFields |= .Icon
                evt.icon          = cxt.wnd!.theme().icon(.FileImage)
                evt.name          = appStrings().act_FilterCaptures
                evt.checked       = libWnd.contentFilter == .Captures

            case .Animations:
                evt.updatedFields |= .Icon
                evt.icon          = cxt.wnd!.theme().icon(.Play)
                evt.name          = appStrings().act_FilterAnimations
                evt.checked       = libWnd.contentFilter == .Animations

            case .ScreenCaptures:
                evt.updatedFields |= .Icon
                evt.icon          = cxt.wnd!.theme().icon(.FileImage)
                evt.name          = appStrings().act_FilterScreenCaptures
                evt.checked       = libWnd.contentFilter == .ScreenCaptures

            case .ImportedCaptures:
                evt.updatedFields |= .Icon
                evt.icon          = cxt.wnd!.theme().icon(.OpenFile)
                evt.name          = appStrings().act_FilterImportedCaptures
                evt.checked       = libWnd.contentFilter == .ImportedCaptures

            case .Images:
                evt.updatedFields |= .Icon
                evt.icon          = cxt.wnd!.theme().icon(.FileImage)
                evt.name          = appStrings().act_FilterImages
                evt.checked       = libWnd.contentFilter == .Images
            }

        case .FavoritesOnly:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.StarFilled)
            evt.updatedFields |= .Name | .Checked
            evt.name          = appStrings().act_FilterFavorites
            evt.checked       = libWnd.favoritesOnly

        case .RatingAny, .Rating1, .Rating2, .Rating3, .Rating4, .Rating5:
            evt.updatedFields |= .Name | .Checked | .RenderingHint
            evt.renderingHint = .ExclusiveGroup
            switch cxt.id
            {
            case .RatingAny:
                evt.updatedFields |= .Icon
                evt.icon          = cxt.wnd!.theme().icon(.Star)
                evt.name          = appStrings().act_FilterAnyRating
                evt.checked       = libWnd.minimumRating == 0

            case .Rating1:
                evt.updatedFields |= .Icon
                evt.icon          = cxt.wnd!.theme().icon(.Star)
                evt.name          = appStrings().act_FilterRating1
                evt.checked       = libWnd.minimumRating == 1

            case .Rating2:
                evt.updatedFields |= .Icon
                evt.icon          = cxt.wnd!.theme().icon(.Star)
                evt.name          = appStrings().act_FilterRating2
                evt.checked       = libWnd.minimumRating == 2

            case .Rating3:
                evt.updatedFields |= .Icon
                evt.icon          = cxt.wnd!.theme().icon(.Star)
                evt.name          = appStrings().act_FilterRating3
                evt.checked       = libWnd.minimumRating == 3

            case .Rating4:
                evt.updatedFields |= .Icon
                evt.icon          = cxt.wnd!.theme().icon(.Star)
                evt.name          = appStrings().act_FilterRating4
                evt.checked       = libWnd.minimumRating == 4

            case .Rating5:
                evt.updatedFields |= .Icon
                evt.icon          = cxt.wnd!.theme().icon(.Star)
                evt.name          = appStrings().act_FilterRating5
                evt.checked       = libWnd.minimumRating == 5
            }

        case .UpToDateLinkedImage:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Update)
            evt.updatedFields |= .Name | .Checked
            evt.name          = appStrings().act_UpToDateLinked
            evt.checked       = libWnd.showUpToDateLinkedImage

        case .UnSavedLinkedImage:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Save)
            evt.updatedFields |= .Name | .Checked
            evt.name          = appStrings().act_UnsavedLinked
            evt.checked       = libWnd.showUnSavedLinkedImage

        case .LinkedImage:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Link)
            evt.updatedFields |= .Name | .Checked
            evt.name          = appStrings().act_FilterHasLinked
            evt.checked       = libWnd.showLinkedImage

        case .UnLinkedImage:
            evt.updatedFields |= .Icon
            evt.icon          = cxt.wnd!.theme().icon(.Link)
            evt.updatedFields |= .Name | .Checked
            evt.name          = appStrings().act_FilterNoLinked
            evt.checked       = libWnd.showUnLinkedImage
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let libWnd = assume cast(*LibraryWnd, cxt.wnd)

        let argument = cxt.arguments.count == 1 ? cxt.arguments[0] : ""
        switch cxt.id
        {
        case .Application: libWnd.setApplicationFilter(argument)
        case .Tag:         libWnd.setTagFilter(argument)
        case .Date:
            if not argument.count
            {
                libWnd.applyDateFilter({})
            }
            else
            {
                for filter in libWnd.dateFilters where libraryDateArgument(deref filter) == argument
                {
                    libWnd.applyDateFilter(deref filter)
                    break
                }
            }

        case .Reset:
            libWnd.contentFilter = .All
            libWnd.favoritesOnly = false
            libWnd.minimumRating = 0
            libWnd.applicationFilter.clear()
            libWnd.tagFilter.clear()
            libWnd.showUpToDateLinkedImage = true
            libWnd.showUnSavedLinkedImage  = true
            libWnd.showLinkedImage         = true
            libWnd.showUnLinkedImage       = true
            libWnd.view.filter()

        case .AllItems:
            libWnd.contentFilter = .All
            libWnd.view.filter()

        case .Captures:
            libWnd.contentFilter = .Captures
            libWnd.view.filter()

        case .Animations:
            libWnd.contentFilter = .Animations
            libWnd.view.filter()

        case .ScreenCaptures:
            libWnd.contentFilter = .ScreenCaptures
            libWnd.view.filter()

        case .ImportedCaptures:
            libWnd.contentFilter = .ImportedCaptures
            libWnd.view.filter()

        case .Images:
            libWnd.contentFilter = .Images
            libWnd.view.filter()

        case .FavoritesOnly:
            libWnd.favoritesOnly = not libWnd.favoritesOnly
            libWnd.view.filter()

        case .RatingAny:
            libWnd.minimumRating = 0
            libWnd.view.filter()

        case .Rating1:
            libWnd.minimumRating = 1
            libWnd.view.filter()

        case .Rating2:
            libWnd.minimumRating = 2
            libWnd.view.filter()

        case .Rating3:
            libWnd.minimumRating = 3
            libWnd.view.filter()

        case .Rating4:
            libWnd.minimumRating = 4
            libWnd.view.filter()

        case .Rating5:
            libWnd.minimumRating = 5
            libWnd.view.filter()

        case .UpToDateLinkedImage:
            libWnd.showUpToDateLinkedImage = not libWnd.showUpToDateLinkedImage
            libWnd.view.filter()

        case .UnSavedLinkedImage:
            libWnd.showUnSavedLinkedImage = not libWnd.showUnSavedLinkedImage
            libWnd.view.filter()

        case .LinkedImage:
            libWnd.showLinkedImage = not libWnd.showLinkedImage
            libWnd.view.filter()

        case .UnLinkedImage:
            libWnd.showUnLinkedImage = not libWnd.showUnLinkedImage
            libWnd.view.filter()
        }

        return true
    }
}

// Gives each year, month and day choice an invariant argument, independent of its row order.
func libraryDateArgument(filter: LibraryDateFilter)->String => Format.toString("%-%-%", filter.year, filter.month, filter.day)
