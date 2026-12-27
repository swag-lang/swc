#global #[Swag.StrictSafety]
#global private
using Core

// The body of a private function tells which of its parameters have to be apart, and its callers prove it.

struct Doc
{
    buffer: Array!{u8}
    name:   Array!{u8}
}

struct Page
{
    #[Swag.View]
    doc:  maybe *Doc
    #[Swag.View]
    peer: maybe *Page
    #[Swag.View]
    side: maybe *Page
    #[Swag.View]
    text: maybe *const u8
}

func firstOf(doc: *const Doc)->u64 => doc.buffer.count != 0 ? doc.buffer[0] : 0

// Keeps a view of the page after the end of the buffer.
func inner(html: *Doc, target: *Page)->u64
{
    let text = target.text
    html.buffer.clear()
    return text ? deref text : 0
}

// Right: the page shows another document.
func rightCall()->u64
{
    var html, other: Doc
    var page: Page
    other.buffer.add(1)
    page.text = ref other.buffer[0]
    return inner(ref html, ref page)
}

// Wrong: the page shows the buffer that ends.
func wrongCall()->u64
{
    var html: Doc
    var page: Page
    html.buffer.add(1)
    page.text = ref html.buffer[0]
    return inner(ref html, ref page)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the page leads to the document, two steps away.
func wrongFar()->u64
{
    var html: Doc
    var page, far: Page
    page.peer = ref far
    far.doc   = ref html
    return inner(ref html, ref page)     // swc-expected-error {{strict_err_shared_argument}}
}

// Leaves the proof to its own callers.
func relay(html: *Doc, target: *Page)->u64 => inner(html, target)

// Right: nothing leads to the document.
func rightRelay()->u64
{
    var html: Doc
    var page: Page
    return relay(ref html, ref page)
}

// Wrong: the page shows the buffer that ends.
func wrongRelay()->u64
{
    var html: Doc
    var page: Page
    html.buffer.add(1)
    page.text = ref html.buffer[0]
    return relay(ref html, ref page)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: another source can call this one, which has to say it.
internal func shownOutside(html: *Doc, target: *Page)->u64
    where ends html.buffer => inner(html, target)     // swc-expected-error {{strict_err_shared_argument}}

// Right: it says it.
internal func saidOutside(html: *Doc, target: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target => inner(html, target)

// Right: the function behind the value is known.
func asValue()->u64
{
    var html: Doc
    var page: Page
    let run: func(*Doc, *Page)->u64 = ref inner
    return run(ref html, ref page)
}

// Wrong: it is known, and the page leads to the document.
func asValueWrong()->u64
{
    var html: Doc
    var page, far: Page
    page.peer = ref far
    far.doc   = ref html
    let run: func(*Doc, *Page)->u64 = ref inner
    return run(ref html, ref page)     // swc-expected-error {{strict_err_shared_argument}}
}

// Calls a function that it does not know.
func takes(html: *Doc, page: *Page, run: func(*Doc, *Page)->u64)->u64 => run(html, page)

// Wrong: the type of the function does not say what it needs.
func asArgument()->u64
{
    var html: Doc
    var page: Page
    return takes(ref html, ref page, ref inner)     // swc-expected-error {{strict_err_missing_clause}}
}

// Does the same as the first one, for a closure.
func innerNoEnd(html: *Doc, target: *Page)->u64
{
    let text = target.text
    html.buffer.clear()
    return text ? deref text : 0
}

// Wrong: the closure calls it with what it captured.
func asClosure()->u64
{
    var html: Doc
    var page, far: Page
    page.peer = ref far
    far.doc   = ref html
    let run: func||()->u64 = func|ref html, ref page|() => innerNoEnd(ref html, ref page)     // swc-expected-error {{strict_err_shared_argument}}
    return run()
}

// Reads no view after the end.
func plain(html: *Doc, target: *Page)->u64
{
    let count = target.text ? 1_u64 : 0
    html.buffer.clear()
    return count
}

// Wrong: an argument never shows what the call ends, even if nothing reads it.
func plainCall()->u64
{
    var html: Doc
    var page: Page
    html.buffer.add(1)
    page.text = ref html.buffer[0]
    let result = plain(ref html, ref page)     // swc-expected-error {{strict_err_shared_argument}}
    page.text = null
    return result
}

// Wrong: the function gives the buffer to a page that the other one can be too.
func joins(html: *Doc, target: *Page)->u64
{
    html.buffer.add(1)
    let peer = target.peer
    if peer
    {
        peer.text = ref html.buffer[0]
    }

    let side = target.side
    let text = side ? side.text : null     // swc-expected-error {{strict_err_ended_view}}
    html.buffer.clear()
    return text ? deref text : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Needs one of the two pages only.
func threeWays(html: *Doc, target, third: *Page)->u64
{
    let text = target.text
    html.buffer.clear()
    return (text ? deref text : 0) + (third.peer ? 1 : 0)
}

// Wrong: the other one shows the buffer by itself.
func onlyThird()->u64
{
    var html: Doc
    var page, third: Page
    html.buffer.add(1)
    third.text = ref html.buffer[0]
    let result = threeWays(ref html, ref page, ref third)     // swc-expected-error {{strict_err_shared_argument}}
    third.text = null
    return result
}

// Ends the buffers of two documents.
func bothEnd(left, right: *Doc, target: *Page)->u64
{
    let text = target.text
    left.buffer.clear()
    right.buffer.clear()
    return text ? deref text : 0
}

// Wrong: the page shows the second one.
func wrongRight()->u64
{
    var left, right: Doc
    var page: Page
    right.buffer.add(1)
    page.text = ref right.buffer[0]
    return bothEnd(ref left, ref right, ref page)     // swc-expected-error {{strict_err_shared_argument}}
}
