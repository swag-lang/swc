#global #[Swag.StrictSafety]
#global private
using Core

// Right code that is refused: an element of each of two lists. By the clause of a list, a result is an element, or a page that one shows, and
// the two lists can show the same one. Without the field `other`, the program is accepted.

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

func ofTwoLists(index: u64)->u64
{
    var pages, others: Array!{Page}
    pages.add({})
    others.add({})
    return empty(ref pages[index], ref others[index])
}
