#global #[Swag.StrictSafety]
#global private
using Core

// Right code that is refused: the function makes a page that shows its window, and a window leads to its pages. `result from window` reads as "one of
// the pages of the window", so that it does not say that a new page shows the window. The program must be accepted.

struct Window
{
    #[Swag.View]
    pages: Array!{*Page}
    count: u64
}

struct Page
{
    #[Swag.View]
    window: maybe *Window
}

internal func create(window: *Window)->*Page
    where result from window
{
    let page = Memory.new!{Page}()
    page.window = window
    return page
}

func reads()->u64
{
    var window: Window
    let page   = create(ref window)
    let parent = page.window
    return parent ? parent.count : 0
}

// The page outlives its window.
func readsAfter()->u64
{
    var page: maybe *Page = null
    if true
    {
        var window: Window
        page = create(ref window)
    }

    let parent = page ? page.window : null
    return parent ? parent.count : 0     // swc-expected-error {{strict_err_ended_view}}
}
