#global #[Swag.StrictSafety]
#global private
using Core

// An object goes in a list of an object of its own type, which owns it. A pointer to an object that has such a list is an element of the list,
// and not its owner: the list has it from then on.

struct Leaf
{
    count: u64
}

struct Page
{
    #[Swag.Owns]
    pages: Array!{*Page}
    #[Swag.View]
    shown: maybe *const Leaf
}

impl Page
{
    mtd opDrop()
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

func addPage(root: *Page, leaf: *const Leaf)
    where ends root.pages
{
    let page = Memory.new!{Page}()
    root.pages.add(page)
    page.shown = leaf     // swc-expected-error {{strict_err_missing_clause}}
}

func readsAfter()->u64
{
    var root: Page
    if true
    {
        var leaf = Leaf{count: 1}
        addPage(ref root, ref leaf)
    }

    let shown = root.pages[0].shown
    return shown ? shown.count : 0
}

// The caller is told.
func setFirst(root: *Page, leaf: *const Leaf)
    where ends root.pages
    where root.pages keeps leaf
{
    let page = Memory.new!{Page}()
    page.shown = leaf
    root.pages.add(page)
}

func addTwice(root: *Page)
    where ends root.pages
{
    let page = Memory.new!{Page}()
    root.pages.add(page)
    root.pages.add(page)     // swc-expected-error {{strict_err_escaping_view}}
}

// The list of the new page is not the one that receives it.
func addWithChild(root: *Page)
    where ends root.pages
{
    let page  = Memory.new!{Page}()
    let inner = Memory.new!{Page}()
    page.pages.add(inner)
    root.pages.add(page)
}

func addThenChild(root: *Page)
    where ends root.pages
{
    let page = Memory.new!{Page}()
    root.pages.add(page)
    page.pages.add(Memory.new!{Page}())     // swc-expected-error {{strict_err_missing_clause}}
}

func clearPages(root: *Page)
    where ends root.pages
    where drops Page
{
    while not root.pages.isEmpty()
    {
        Memory.delete(root.pages.popBack())
    }
}

func readsAfterClear(root: *Page)->u64
    where ends root.pages
    where drops Page
{
    if root.pages.isEmpty()
    {
        return 0
    }

    let page = root.pages[0]
    clearPages(root)
    return page.pages.count     // swc-expected-error {{strict_err_ended_view}}
}

// `drops T` tells that the value ends, and says nothing of what it leads to when it is an address.
func clearsInside!{T}(value: T)
    where drops T
{
    value.pages.clear()     // swc-expected-error {{strict_err_missing_clause}}
}

func runsInside(root: *Page)
{
    clearsInside(root)
}
