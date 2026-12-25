#global #[Swag.StrictSafety]
#global public
using Core

// The caller ties what a new object owns, at each level, though the clause or the type of the result does not lead there by a view.

struct Leaf
{
    count: u64
}

struct Text
{
    #[Swag.View]
    leaf: maybe *const Leaf
}

struct Page
{
    #[Swag.Owns]
    pages: Array!{*Page}
    #[Swag.Owns]
    texts: Array!{*Text}
    count: u64
}

impl Page
{
    mtd opDrop()
        where ends .pages
        where ends .texts
        where drops Page
        where drops Text
    {
        while .texts.count
        {
            Memory.delete(.texts.popBack())
        }

        #[Swag.Trusted("a page is in one list")]
        {
            while .pages.count
            {
                Memory.delete(.pages.popBack())
            }
        }
    }
}

func makeText(leaf: *const Leaf)->*Page
{
    let page = Memory.new!{Page}()
    let text = Memory.new!{Text}()
    text.leaf = leaf
    page.texts.add(text)
    return page
}

func makeDeep(leaf: *const Leaf)->*Page
{
    let page = Memory.new!{Page}()
    let next = Memory.new!{Page}()
    let last = Memory.new!{Page}()
    let text = Memory.new!{Text}()
    text.leaf = leaf
    last.texts.add(text)
    next.pages.add(last)
    page.pages.add(next)
    return page
}

func makeUnsaid(leaf: *const Leaf)->*Page
    where result from nothing
{
    let page = Memory.new!{Page}()
    let text = Memory.new!{Text}()
    text.leaf = leaf
    page.texts.add(text)
    return page     // swc-expected-error {{strict_err_wrong_result}}
}

func readsText()->u64
{
    var page: maybe *Page
    if true
    {
        let leaf = Leaf{count: 1}
        page = makeText(ref leaf)
    }

    if page!.texts.isEmpty()     // swc-expected-error {{strict_err_ended_view}}
    {
        return 0
    }

    let leaf = page.texts[0].leaf
    return leaf ? leaf.count : 0
}

func readsDeep()->u64
{
    var page: maybe *Page
    if true
    {
        let leaf = Leaf{count: 1}
        page = makeDeep(ref leaf)
    }

    let last = page!.pages[0].pages[0]     // swc-expected-error {{strict_err_ended_view}}
    let leaf = last.texts[0].leaf
    return leaf ? leaf.count : 0
}

// Right: the leaf is still there.
func readsBefore()->u64
{
    let leaf  = Leaf{count: 1}
    let page  = makeDeep(ref leaf)
    let other = makeText(ref leaf)
    let last  = page.pages[0].pages[0]
    let shown = last.texts[0].leaf
    let near  = other.texts[0].leaf
    return (shown ? shown.count : 0) + (near ? near.count : 0)
}
