using Core, Gui

// The commands that filter the library by kind, favorite, rating, and linked-image state.
struct ActionLibFilter {}

impl ActionLibFilter
{
    const Menu                = "capture.library.filter.menu"
    const Reset               = "capture.library.filter.reset"
    const Date                = "capture.library.filter.date"
    const Application         = "capture.library.filter.application"
    const Tag                 = "capture.library.filter.tag"
    const AllItems            = "capture.library.filter.allItems"
    const Captures            = "capture.library.filter.captures"
    const ScreenCaptures      = "capture.library.filter.screenCaptures"
    const ImportedCaptures    = "capture.library.filter.importedCaptures"
    const Images              = "capture.library.filter.images"
    const Animations          = "capture.library.filter.animations"
    const FavoritesOnly       = "capture.library.filter.favoritesOnly"
    const RatingAny           = "capture.library.filter.ratingAny"
    const Rating1             = "capture.library.filter.rating1"
    const Rating2             = "capture.library.filter.rating2"
    const Rating3             = "capture.library.filter.rating3"
    const Rating4             = "capture.library.filter.rating4"
    const Rating5             = "capture.library.filter.rating5"
    const UpToDateLinkedImage = "capture.library.filter.upToDateLinkedImage"
    const LinkedImage         = "capture.library.filter.linkedImage"
    const UnSavedLinkedImage  = "capture.library.filter.unSavedLinkedImage"
    const UnLinkedImage       = "capture.library.filter.unLinkedImage"
}

struct NamedFilterOptions
{
    name: String
}

private struct DateFilterOptions
{
    date: String
}

impl IActionUI for ActionLibFilter
{
    mtd impl accept(cxt: ActionContext)->bool => acceptsCommandFamily(cxt.id, "capture.library.filter.") and libraryWndOf(cxt) != null

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let libWnd = unwrap libraryWndOf(cxt)

        switch cxt.id
        {
        case .Menu:
            evt.name = appStrings().ui_BarFilter
            evt.icon = libWnd.theme().icon(.Filter)
            evt.updatedFields |= .Name | .Icon

        case .Date, .Application, .Tag:
            let texts = appStrings()
            switch cxt.id
            {
            case .Date:
                evt.name         = texts.lens_Dates
                evt.argumentHelp = "Use date: with a date filter identifier from the examples. Omit it to clear the filter."
                evt.argumentType = #typeof(DateFilterOptions)

            case .Application:
                evt.name         = texts.act_Application
                evt.argumentHelp = "Use name: with an application name. Omit it to clear the filter."
                evt.argumentType = #typeof(NamedFilterOptions)

            case .Tag:
                evt.name         = texts.act_Tags
                evt.argumentHelp = "Use name: with a tag. Omit it to clear the filter."
                evt.argumentType = #typeof(NamedFilterOptions)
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
        let libWnd = unwrap libraryWndOf(cxt)

        switch cxt.id
        {
        case .Menu:
            libWnd.showFilterOptions(libWnd.filterBtn)

        case .Application, .Tag:
            var options: NamedFilterOptions
            if cxt.arguments.count == 1 and not Commands.isNamed(#typeof(NamedFilterOptions), cxt.arguments[0])
            {
                options.name = cxt.arguments[0]
            }
            else
            {
                discard catch Commands.parse(ref options, cxt.arguments) { return true; }
            }

            if cxt.id == .Application
            {
                libWnd.setApplicationFilter(options.name)
            }
            else
            {
                libWnd.setTagFilter(options.name)
            }

        case .Date:
            var options: DateFilterOptions
            if cxt.arguments.count == 1 and not Commands.isNamed(#typeof(DateFilterOptions), cxt.arguments[0])
            {
                options.date = cxt.arguments[0]
            }
            else
            {
                discard catch Commands.parse(ref options, cxt.arguments) { return true; }
            }

            if options.date.isEmpty()
            {
                libWnd.applyDateFilter({})
            }
            else
            {
                for filter in libWnd.dateFilters where libraryDateArgument(deref filter) == options.date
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
