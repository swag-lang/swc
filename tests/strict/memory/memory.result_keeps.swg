#global #[Swag.StrictSafety]
#global private
using Core

// `result keeps y`: the result can be an object that the function made, and what it shows is `y`. The callers know that it is new, so that
// what `y` owns has a name of its own.

struct Leaf
{
    items: Array!{u64}
    count: u64
}

struct Text
{
    #[Swag.View]
    leaf: maybe *const Leaf
}

struct Base
{
    #[Swag.View]
    main: maybe *const Leaf
}

struct Page
{
    using base: Base
    #[Swag.Owns]
    texts: Array!{*Text}
    #[Swag.View]
    shown: maybe *const Leaf
    #[Swag.View]
    text: maybe *Text
    #[Swag.View]
    items: maybe [..] const u64
    count: u64
}

struct Window
{
    #[Swag.Owns]
    pages: Array!{*Page}
    leaf:  Leaf
    #[Swag.View]
    style: maybe *const Leaf
}

impl Page
{
    mtd opDrop()
        where ends .texts
        where drops Text
    {
        #[Swag.Trusted("a text is in one list")]
        {
            while .texts.count
            {
                Memory.delete(.texts.popBack())
            }
        }
    }
}

impl Window
{
    mtd opDrop()
        where ends .pages
        where drops Page
    {
        .clearPages()
    }

    mtd clearPages()
        where ends .pages
        where drops Page
    {
        #[Swag.Trusted("a page is in one list")]
        {
            while .pages.count
            {
                Memory.delete(.pages.popBack())
            }
        }
    }
}

func makeUnsaid(leaf: *const Leaf)->*Page
    where result from nothing
{
    let page = Memory.new!{Page}()
    page.shown = leaf
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

func makeOther(leaf, other: *const Leaf)->*Page
    where result keeps other
{
    let page = Memory.new!{Page}()
    page.shown = leaf
    page.count = other.count
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

func makeBaseOther(leaf, other: *const Leaf)->*Page
    where result keeps other
{
    let page = Memory.new!{Page}()
    page.main  = leaf
    page.shown = other
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

// What the leaf owns has a name of its own.
func makeItemsUnsaid(leaf: *const Leaf)->*Page
    where result keeps leaf
{
    let page = Memory.new!{Page}()
    page.items = leaf.items.toSlice()
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

func makeStyledUnsaid(window: *const Window)->*Page
    where result keeps window
{
    let page = Memory.new!{Page}()
    page.shown = window.style
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

// The page is not new each time.
func addOrOld(window: *Window)->*Page
    where result keeps window
    where ends window.pages
{
    if window.pages.count
    {
        return window.pages[0]     // swc-expected-error {{strict_err_wrong_result}}
    }

    return addPage(window)
}

func lastOfLoop(window: *Window)->*Page
    where result keeps window
    where ends window.pages
{
    var page = addPage(window)
    for other in window.pages
    {
        page = other
    }

    return page     // swc-expected-error {{strict_err_wrong_result}}
}

func oneOfTwo(window: *Window, isOld: bool)->*Page
    where result keeps window
    where ends window.pages
{
    var page = addPage(window)
    if isOld
    {
        page = window.pages[0]
    }

    return page     // swc-expected-error {{strict_err_wrong_result}}
}

func fromOldOrNew(window: *Window)->*Page
    where result keeps window
    where ends window.pages
{
    let page = firstPage(window)
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

// The clause says what the page shows, and not what a text that it shows shows.
func makeFar(leaf: *const Leaf)->*Page
    where result keeps leaf
{
    let page = Memory.new!{Page}()
    let text = Memory.new!{Text}()
    text.leaf = leaf
    page.text = text
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

// The window of the function ends with it.
func makeOfCopy(window: Window)->*Page
    where result keeps window
{
    let page = Memory.new!{Page}()
    page.shown = ref window.leaf
    return page     // swc-expected-error {{strict_err_escaping_view}}
}

func makeOfLocal()->*Page
    where result from nothing
{
    var leaf: Leaf
    let page = makePage(ref leaf)
    return page     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: the clause names what the page shows.
func makePage(leaf: *const Leaf)->*Page
    where result keeps leaf
{
    let page = Memory.new!{Page}()
    page.shown = leaf
    return page
}

// The base is a part of the object.
func makeBase(leaf: *const Leaf)->*Page
    where result keeps leaf
{
    let page = Memory.new!{Page}()
    page.main = leaf
    return page
}

func makeStyled(window: *const Window)->*Page
    where result keeps window.style
{
    let page = Memory.new!{Page}()
    page.shown = window.style
    return page
}

func makeInside(window: *const Window)->*Page
    where result keeps window
{
    let page = Memory.new!{Page}()
    page.shown = ref window.leaf
    return page
}

func makeItems(leaf: *const Leaf)->*Page
    where result keeps leaf.items
{
    let page = Memory.new!{Page}()
    page.items = leaf.items.toSlice()
    return page
}

func makeAgain(leaf: *const Leaf, isBase: bool)->*Page
    where result keeps leaf => isBase ? makeBase(leaf) : makePage(leaf)

func makeWithText(leaf: *const Leaf)->*Page
    where result keeps leaf
{
    let page = Memory.new!{Page}()
    let text = Memory.new!{Text}()
    text.leaf = leaf
    page.texts.add(text)
    return page
}

func addPage(window: *Window)->*Page
    where result keeps window
    where ends window.pages
{
    let page = Memory.new!{Page}()
    window.pages.add(page)
    return page
}

func addShown(window: *Window, leaf: *const Leaf)->*Page
    where result keeps window
    where result keeps leaf
    where window.pages keeps leaf
    where ends window.pages
{
    let page = Memory.new!{Page}()
    window.pages.add(page)
    page.shown = leaf
    return page
}

// An old page, or a new one.
func firstPage(window: *Window)->*Page
    where result from window
    where result keeps window
    where ends window.pages => window.pages.count ? window.pages[0] : addPage(window)

// Right: a window that is a copy shows the same style.
func makeCopied(window: Window)->*Page
    where result keeps window
{
    let page = Memory.new!{Page}()
    page.shown = window.style
    return page
}

func readsLeafAfter()->u64
{
    var page: maybe *Page
    if true
    {
        var leaf: Leaf
        page = makePage(ref leaf)
    }

    let shown = page!.shown     // swc-expected-error {{strict_err_ended_view}}
    return shown ? shown.count : 0
}

func readsBaseAfter()->u64
{
    var page: maybe *Page
    if true
    {
        var leaf: Leaf
        page = makeBase(ref leaf)
    }

    let shown = page!.main     // swc-expected-error {{strict_err_ended_view}}
    return shown ? shown.count : 0
}

func readsTextAfter()->u64
{
    var page: maybe *Page
    if true
    {
        var leaf: Leaf
        page = makeWithText(ref leaf)
    }

    let leaf = page!.texts[0].leaf     // swc-expected-error {{strict_err_ended_view}}
    return leaf ? leaf.count : 0
}

func readsItemsAfter()->u64
{
    var leaf: Leaf
    let page = makeItems(ref leaf)
    leaf.items.add(1)
    let items = page.items     // swc-expected-error {{strict_err_ended_view}}
    return items ? items.count : 0
}

func readsAfterWindow()->u64
{
    var page: maybe *Page
    if true
    {
        var window: Window
        page = addPage(ref window)
    }

    return page!.count     // swc-expected-error {{strict_err_ended_view}}
}

func readsAfterClear(window: *Window)->u64
    where ends window.pages
    where drops Page
{
    let page = addPage(window)
    window.clearPages()
    return page.count     // swc-expected-error {{strict_err_ended_view}}
}

func readsFirstAfter(window: *Window)->u64
    where ends window.pages
    where drops Page
{
    let page = firstPage(window)
    window.clearPages()
    return page.count     // swc-expected-error {{strict_err_ended_view}}
}

struct Desk
{
    #[Swag.View]
    page: maybe *Page
}

func keepsPage(desk: *Desk, window: *Window)
    where ends window.pages
{
    desk.page = addPage(window)     // swc-expected-error {{strict_err_missing_clause}}
}

// The page is in the window, which outlives the leaf.
func showsLocal(window: *Window)
    where ends window.pages
{
    var leaf: Leaf
    let page = addPage(window)
    page.shown = ref leaf     // swc-expected-error {{strict_err_escaping_view}}
}

func showsOther(window: *Window, leaf: *const Leaf)
    where ends window.pages
{
    let page = addPage(window)
    page.shown = leaf     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: a second page leaves the first one.
func usesTwo()->u64
{
    var leaf:   Leaf
    var window: Window
    let first  = addShown(ref window, ref leaf)
    let second = addShown(ref window, ref leaf)
    second.count = 1
    first.count  = 2
    let shown = first.shown
    return first.count + second.count + window.pages.count + (shown ? shown.count : 0)
}
