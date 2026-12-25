#global #[Swag.StrictSafety]
#global private
using Core

// What a function gives to the object that it makes, by a call, a list, a closure or a move: `result keeps` has to say it.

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

impl Page
{
    mtd setup(leaf: *const Leaf)
        where .shown keeps leaf
    {
        .shown = leaf
    }

    mtd setupText(leaf: *const Leaf)
        where .texts keeps leaf
        where ends .texts
    {
        let text = Memory.new!{Text}()
        text.leaf = leaf
        .texts.add(text)
    }
}

func setsOther(leaf, other: *const Leaf)->*Page
    where result keeps other
{
    let page = Memory.new!{Page}()
    page.shown = other
    page.setup(leaf)
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

func setsOtherText(leaf, other: *const Leaf)->*Page
    where result keeps other
{
    let page = Memory.new!{Page}()
    page.shown = other
    page.setupText(leaf)
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

func leavesUnsaid(window: *Window, other: *const Leaf)->*Page
    where result keeps other
    where ends window.pages
{
    let page = Memory.new!{Page}()
    page.shown = other     // swc-expected-error {{strict_err_missing_clause}}
    window.pages.add(page)
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

// The texts come with what they show.
func movesTexts(old: *Page, other: *const Leaf)->*Page
    where result keeps other
    where ends old.texts
{
    let page = Memory.new!{Page}()
    page.shown = other
    page.texts = #move old.texts
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

func takesTexts(old: *Page, other: *const Leaf)->*Page
    where result keeps other
    where ends old.texts
{
    let page = Memory.new!{Page}()
    page.shown = other
    while old.texts.count
    {
        page.texts.add(old.texts.popBack())
    }
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

// The page of an earlier turn.
func makesInLoop(leaf, other: *const Leaf, n: u64)->*Page
    where result keeps other
{
    var page = Memory.new!{Page}()
    for i in n
    {
        page       = Memory.new!{Page}()
        page.shown = i == 1 ? leaf : other
    }
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

func writesInClosure(leaf, other: *const Leaf)->*Page
    where result keeps other
{
    let page = Memory.new!{Page}()
    page.shown = other
    let set = func|page, leaf|() { page.shown = leaf }
    set()
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

func givesBack(page: *Page, leaf: *const Leaf)->*Page
    where result keeps leaf
{
    page.count = leaf.count
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

func showsLocal(leaf: *const Leaf)->*Page
    where result keeps leaf
{
    let page = Memory.new!{Page}()
    var other: Leaf
    page.shown = ref other
    page.main  = leaf
    return page     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: the calls say what they keep.
func makeBySetup(leaf: *const Leaf)->*Page
    where result keeps leaf
{
    let page = Memory.new!{Page}()
    page.setup(leaf)
    return page
}

func makeBySetupText(leaf: *const Leaf)->*Page
    where result keeps leaf
{
    let page = Memory.new!{Page}()
    page.setupText(leaf)
    return page
}

// Right: a clause can say more than what the body does.
func showsNothing(leaf: *const Leaf)->*Page
    where result keeps leaf
{
    let page = Memory.new!{Page}()
    page.count = leaf.count
    return page
}

// What a closure captured is what the clause names.
struct Button
{
    #[Swag.View]
    hook: maybe func||(u64)
}

func makeButton(hook: maybe func||(u64) = null)->*Button
    where result keeps hook
{
    let button = Memory.new!{Button}()
    button.hook = hook
    return button
}

func makeAgain(hook: maybe func||(u64) = null)->*Button
    where result keeps hook => makeButton(hook)

func usesAfter()
{
    var button: maybe *Button
    if true
    {
        var total: u64
        button = makeButton(func|ref total|(x) { total += x })
    }
    let hook = button!.hook     // swc-expected-error {{strict_err_ended_view}}
    if hook
    {
        hook(1)
    }
}
