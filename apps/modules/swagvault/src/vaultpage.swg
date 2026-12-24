using Core, Gui, Pixel

// The column every page of the window stands in.
//
// A page is a measured column centred in the window, not a card: the window's ground is the page,
// and only space separates its parts. The list rows and the unfolded vault reach a little past
// the column on both sides, so their words line up with the title while their grounds keep air
// around them.
const PageColumnWidth = 584_f32     // Width of the column the words of a page stand in.
const PageGutter      = 32_f32      // Least air kept between the column and a window edge.
const PageTop         = 64_f32      // Distance from the top of the window to the head of a page.
const PageFoot        = 48_f32      // The foot of the window; a centred column is centred above it.
const ListTop         = 64_f32      // Distance from the strip to the title of the list.
const PageTitleSize   = 40_u32      // Size of a page title.
const PageNavGap      = 16_f32      // Air between page navigation and the title below it.
const PageHeadGap     = 32_f32      // Air between the head of a page and what it introduces.
const RowOutset       = 28_f32      // How far a row's ground reaches past the column on each side.

// The head of a page reached from the list: the way back, the title, and the sentence under it.
struct PageHead
{
    late
    {
        back:  *IconButton
        title: *Label
    }

    help: maybe *Label
}

impl PageHead
{
    // Creates the head at the top of `column`. A null `help` leaves the title alone.
    func create(column: *StackLayoutCtrl, title: string, help: maybe string)->PageHead
        where result from nothing
        where ends column
    {
        let back = createQuietLink(column, appStrings().ui_BackToVaults)

        let titleLabel = createPageTitle(column, title)
        titleLabel.margin.y = PageNavGap

        var helpLabel: maybe *Label
        if help
        {
            helpLabel = createPageHelp(column, help)
        }

        return PageHead{back, titleLabel, helpLabel}
    }

    // Says the head again in the language now active.
    mtd retranslate(title: string, help: maybe string)
    {
        .back.setText(appStrings().ui_BackToVaults)
        .title.setText(title)
        if help
        {
            .help?.setText(help)
        }
    }
}

// Creates the vertical column of a page, empty, for the caller to fill and [[placePageColumn]] to place.
func createPageColumn(page: *Wnd)->*StackLayoutCtrl
    where ends page.children
{
    with let result = StackLayoutCtrl.create(page, .Top)
    {
        .backgroundStyle = .Transparent
        .spacing         = 0
    }

    return result
}

// Creates the title of a page: a name set large and heavy, as tall as its own line box.
func createPageTitle(parent: *Wnd, title: string)->*Label
{
    let font        = parent.theme().createDefaultFont(PageTitleSize, .Bold)
    with let result = Label.create(parent, title, {0, 0, 0, font.height})
    {
        .setTextAlignment(.Left, .Top)
        .style.setFont(font, .Regular)
    }

    return result
}

func createPageHelp(parent: *Wnd, text: string)->*Label
    where result from nothing
    where ends parent.children
{
    with let result = Label.create(parent, text, {}, null, .WordWrap | .SecondaryText | .AutoHeight)
    {
        .margin.y = 8
        .setTextAlignment(.Left, .Top)
    }

    return result
}

// Creates a quiet word that acts: its words alone, a ground only under the pointer.
//
// Its words line up with the column it stands in, so the ground it shows under the pointer reaches
// into the margin rather than pushing the words inwards.
func createQuietLink(parent: *Wnd, text: string)->*IconButton
    where result from nothing
    where ends parent
{
    with let result = IconButton.create(parent, {}, Math.Rectangle{0, 0, 0, parent.themeMetrics().btnPush_Height}, flags: .CenterContent)
    {
        .preferredSize.x   = 0     // The width is the words', measured; the button keeps no floor of its own.
        .layoutSpec.alignX = .Start
        .margin.x          = -parent.themeMetrics().btnIcon_Padding
        .setForm(.RoundedRectangle)
        .setText(text)
    }

    return result
}

// Returns the width, horizontal position and top shared by the page columns.
func pageColumnBounds(roomWidth: f32)->Math.Rectangle
{
    let width = Math.min(PageColumnWidth, Math.max(0, roomWidth - 2 * PageGutter))
    return {Math.round((roomWidth - width) * 0.5), PageTop, width, 0}
}

// Places `column` in `page`: centred across, at the head of the page or, when `centred`, in its
// middle. The column is as tall as what it holds at the width it is given.
func placePageColumn(page: *Wnd, column: *Wnd, centred = false)
{
    let room   = page.clientRect()
    var bounds = pageColumnBounds(room.width)
    bounds.height = Math.ceil(column.measure(Math.Point{bounds.width, 0}).preferred.y)
    if centred
    {
        bounds.y = Math.max(bounds.y, Math.round((room.height - PageFoot - bounds.height) * 0.5))
    }

    column.arrange(bounds)

    // A new wording can change what the column holds without changing its size.
    column.applyLayout()
}
