#global #[Swag.StrictSafety]
#global private
using Core

// Two calls that give an element of one list can give the same one, whatever the fields of the element show.

struct Page
{
    buffer: Array!{u8}
    #[Swag.View]
    other:  maybe *Page
}

func empty(html: *Page, target: *Page)->u64
    where ends html.buffer
{
    let bytes = target.buffer.toSlice()
    html.buffer.clear()
    return bytes.count != 0 ? bytes[0] : 0
}

func byIndex(index, other: u64)->u64
{
    var pages: Array!{Page}
    pages.add({})
    return empty(ref pages[index], ref pages[other])     // swc-expected-error {{strict_err_shared_argument}}
}

func byName(index, other: u64)->u64
{
    var pages: Array!{Page}
    pages.add({})
    let first  = ref pages[index]
    let second = ref pages[other]
    return empty(first, second)     // swc-expected-error {{strict_err_shared_argument}}
}

struct Desk
{
    private pages: Array!{Page}
}

func byField(desk: *Desk, index, other: u64)->u64
{
    return empty(ref desk.pages[index], ref desk.pages[other])     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: another object than the element.
func withAnother(index: u64)->u64
{
    var pages: Array!{Page}
    var page: Page
    pages.add({})
    return empty(ref pages[index], ref page) + empty(ref page, ref pages[index])
}
