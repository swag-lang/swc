#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: an object goes in a list of an object of its own type, which owns it. The checker takes the new object for the
// owner of the list, so that it does not know that the list has it: nothing asks for the clause 'root.pages keeps leaf'.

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
