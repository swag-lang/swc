#global #[Swag.StrictSafety]
#global private
using Core

// `apart from` says that what a function ends is not shown by the parameters that it names. The body keeps the views that came from them, however
// far, and from nothing else.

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

// Reads the first byte.
func firstOf(doc: *const Doc)->u64 => doc.buffer.count != 0 ? doc.buffer[0] : 0

// Wrong: without the clause, the page can show the text of the document.
func unsaid(html: *Doc, target: *Page)->u64
    where ends html.buffer
{
    let text = target.text
    html.buffer.clear()
    return text ? deref text : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Right: each call proves that the page leads to nothing of the buffer.
func said(html: *Doc, target: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    let text = target.text
    html.buffer.clear()
    return text ? deref text : 0
}

// Right: what the page leads to is apart too.
func saidFar(html: *Doc, target: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    let peer = target.peer
    if not peer
    {
        return 0
    }

    let doc = peer.doc
    if not doc
    {
        return 0
    }

    let bytes = doc.buffer.toSlice()
    let text  = peer.text
    html.buffer.clear()
    return (bytes.count != 0 ? bytes[0] : 0) + (text ? deref text : 0)
}

// Wrong: the clause does not name the page that the view came from.
func notNamed(html: *Doc, target, third: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    discard target
    let text = third.text
    html.buffer.clear()
    return text ? deref text : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the view can come from the page that the clause does not name.
func eitherOne(html: *Doc, target, third: *Page, isThird: bool)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    let text = isThird ? third.text : target.text
    html.buffer.clear()
    return text ? deref text : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: another field ends, and the clause says nothing of it.
func otherField(html: *Doc, target: *Page)->u64
    where ends html.buffer
    where ends html.name
    where html.buffer apart from target
{
    let text = target.text
    html.name.clear()
    html.buffer.clear()
    return text ? deref text : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the function gives the buffer to a page that the other one can be too.
func joinsByAlias(html: *Doc, target: *Page)->u64
    where ends html.buffer
    where target.peer keeps html.buffer
    where html.buffer apart from target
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

// Wrong: the same with a view of a page that the clause does not name.
func joinsByThird(html: *Doc, target, third: *Page)->u64
    where ends html.buffer
    where target.peer keeps third.text
    where html.buffer apart from target
{
    let peer = target.peer
    if peer
    {
        peer.text = third.text
    }

    let side = target.side
    let text = side ? side.text : null
    html.buffer.clear()
    return text ? deref text : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Gives the text of a page to another one.
func link(target, third: *Page)
    where target.peer keeps third.text
{
    let peer = target.peer
    if peer
    {
        peer.text = third.text
    }
}

// Wrong: a call does it.
func joinsByCall(html: *Doc, target, third: *Page)->u64
    where ends html.buffer
    where target.peer keeps third.text
    where html.buffer apart from target
{
    link(target, third)
    let side = target.side
    let text = side ? side.text : null
    html.buffer.clear()
    return text ? deref text : 0     // swc-expected-error {{strict_err_ended_view}}
}

struct Pair
{
    #[Swag.View]
    left:  maybe *const u8
    #[Swag.View]
    right: maybe *const u8
}

// Right: a variable tells which view is which.
func throughLocal(html: *Doc, target, third: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    var pair: Pair
    pair.left  = target.text
    pair.right = third.text
    html.buffer.clear()
    let left = pair.left
    return left ? deref left : 0
}

// Wrong: the other view of this variable.
func throughLocalWrong(html: *Doc, target, third: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    var pair: Pair
    pair.left  = target.text
    pair.right = third.text
    html.buffer.clear()
    let right = pair.right     // swc-expected-error {{strict_err_ended_view}}
    return right ? deref right : 0
}

// Wrong at the second turn only.
func inLoop(html: *Doc, target: *Page, pages: [..] *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    var result: u64
    var at = target.text
    for page in pages
    {
        html.buffer.clear()
        result += at ? deref at : 0     // swc-expected-error {{strict_err_ended_view}}
        at     =  page.text     // swc-expected-error {{strict_err_ended_view}}
    }

    return result
}

// Ends every buffer.
func endAll(doc: *Doc)
    where ends any Doc.buffer
{
    discard doc
}

// Wrong: `ends any` is about each document, the ones that the page shows among them.
func byAny(html: *Doc, target: *Page)->u64
    where ends any Doc.buffer
    where ends html.buffer
    where html.buffer apart from target
{
    let text = target.text
    html.buffer.clear()
    endAll(html)
    return text ? deref text : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the view goes in a copy of a page.
func madeObject(html: *Doc, target: *Page)->u64
    where ends html.buffer
    where target.peer keeps html.buffer
    where html.buffer apart from target
{
    html.buffer.add(1)
    var other: Page
    other.text = ref html.buffer[0]
    let peer = target.peer
    if peer
    {
        deref peer = other
    }

    let side = target.side
    let text = side ? side.text : null     // swc-expected-error {{strict_err_ended_view}}
    html.buffer.clear()
    return text ? deref text : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Right: a closure can be apart too.
func runs(html: *Doc, target: *Page, run: func||()->maybe *const u8)->u64
    where ends html.buffer
    where html.buffer apart from run
{
    discard target
    let text = run()
    html.buffer.clear()
    return text ? deref text : 0
}

// Wrong: the view came from the document itself.
func ownText(html: *Doc, target: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    let text = html.buffer.count != 0 ? ref html.buffer[0] : null
    discard target
    html.buffer.clear()
    return text ? deref text : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Right: a loop goes from one page to the next.
func walks(html: *Doc, target: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    var result: u64
    var at = target.peer
    while at
    {
        let page = at
        let text = page.text
        html.buffer.clear()
        result += text ? deref text : 0
        at     =  page.peer
    }

    return result
}

// Wrong: the loop goes on with a page that the clause does not name.
func walksThird(html: *Doc, target, third: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    var result: u64
    var at = target.peer
    while at
    {
        let page = at
        let text = page.text     // swc-expected-error {{strict_err_ended_view}}
        html.buffer.clear()
        result += text ? deref text : 0     // swc-expected-error {{strict_err_ended_view}}
        at     =  third.peer
    }

    return result
}

// Wrong: the variable can have the other page.
func swapped(html: *Doc, target, third: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    var at = target
    if third.side
    {
        at = third
    }

    let text = at.text
    html.buffer.clear()
    return text ? deref text : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: one of the four ways is not apart.
func oneOfFour(html: *Doc, target, third: *Page, which: u64)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    var at = target.text
    if which == 1
    {
        at = null
    }
    else if which == 2
    {
        let peer = target.peer
        at = peer ? peer.text : null
    }
    else if which == 3
    {
        let peer = third.peer
        at = peer ? peer.text : null
    }

    html.buffer.clear()
    return at ? deref at : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: a page of the list can be the last one.
func lastOfAll(html: *Doc, target: *Page, pages: [..] *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    var at = target.peer
    for page in pages
    {
        let next = at ? at.peer : null
        at = next ? next : page.side
    }

    let text = at ? at.text : null
    html.buffer.clear()
    return text ? deref text : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Gives a text to a pair.
func setPair(pair: *Pair, text: maybe *const u8)
    where pair.left keeps text
{
    if text
    {
        pair.left = text
    }
}

// Wrong: a call gives a view of another page to the variable.
func byCallLocal(html: *Doc, target, third: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    var pair: Pair
    pair.left = target.text
    setPair(ref pair, third.text)
    html.buffer.clear()
    let left = pair.left     // swc-expected-error {{strict_err_ended_view}}
    return left ? deref left : 0
}

// Wrong: the same, two steps away.
func byCallWhole(html: *Doc, target, third: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    var page: Page
    page.text = target.text
    page.peer = target.peer
    link(ref page, third)     // swc-expected-error {{strict_err_missing_clause}}
    html.buffer.clear()
    let peer = page.peer
    let text = peer ? peer.text : null     // swc-expected-error {{strict_err_ended_view}}
    return text ? deref text : 0
}

// Right: a copy shows what the page did.
func copied(html: *Doc, target: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    let page = deref target
    html.buffer.clear()
    let text = page.text
    return text ? deref text : 0
}

// Wrong: the copy can be the one of another page.
func copiedWrong(html: *Doc, target, third: *Page, isThird: bool)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    var page = deref target
    if isThird
    {
        page = deref third
    }

    html.buffer.clear()
    let text = page.text     // swc-expected-error {{strict_err_ended_view}}
    return text ? deref text : 0
}
