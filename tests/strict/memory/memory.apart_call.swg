#global #[Swag.StrictSafety]
#global private
using Core

// A call of a function with a clause `apart from` proves that the arguments that the clause names lead to nothing of what ends.

struct Leaf
{
    items: Array!{u64}
    count: u64
}

struct Page
{
    buffer: Array!{u8}
    name:   String
    #[Swag.View]
    other:  maybe *Page
    #[Swag.View]
    text:   maybe *const u8
}

// Returns the name of a page.
func bytesOf(page: *const Page)->string
    where result from page.name => page.name.toString()

struct Holder
{
    #[Swag.View]
    page: maybe *Page
}

interface ITarget
{
    mtd put(value: u8),
}

struct Sink
{
    #[Swag.View]
    page: maybe *Page
}

impl ITarget for Sink
{
    mtd impl put(_: u8)
    {
        if .page
        {
            discard .page.count()
        }
    }
}

impl Page
{
    mtd const count()->u64 => .buffer.count
}

// The function under the clause: `target` stays readable after the end.
// Each of these ends the buffer of a page, and reads the other argument then.
func write(html: *Page, target: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target
{
    let size = target.buffer.count
    html.buffer.clear()
    return size + target.buffer.count
}

func writeView(html: *Page, bytes: [..] const u8)->u64
    where ends html.buffer
    where html.buffer apart from bytes
{
    html.buffer.clear()
    return bytes.count != 0 ? bytes[0] : 0
}

func writeAll(html: *Page, first: [..] const u8, second: [..] const u8)->u64
    where ends html.buffer
    where html.buffer apart from first, second
{
    html.buffer.clear()
    return first.count + second.count
}

func writeTo(html: *Page, target: ITarget)
    where ends html.buffer
    where html.buffer apart from target
{
    html.buffer.clear()
    target.put(1)
}

func writeRun(html: *Page, run: func||()->u64)->u64
    where ends html.buffer
    where html.buffer apart from run
{
    html.buffer.clear()
    return run()
}

func writeAny(html: *Page, value: any)
    where ends html.buffer
    where html.buffer apart from value
{
    html.buffer.clear()
    discard value
}

// Wrong: the same object twice.
func sameName(page: *Page)->u64 => write(page, page)     // swc-expected-error {{strict_err_shared_argument}}

// Wrong: the same, by another name.
func sameByCopy(page: *Page)->u64
{
    let other = page
    return write(page, other)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the same, by a field.
func sameByField(page: *Page, holder: *Holder)->u64
    where holder keeps page
{
    holder.page = page
    let seen = holder.page
    return seen ? write(page, seen) : 0     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_shared_argument}}
}

// Wrong: the same, by its address.
func sameLocal()->u64
{
    var page: Page
    let first = ref page
    return write(first, ref page)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the callers do not know what the second one must not show.
internal func twoParameters(first, second: *Page)->u64
    where ends first.buffer => write(first, second)     // swc-expected-error {{strict_err_shared_argument}}

// Right: two objects.
func twoLocals()->u64
{
    var first, second: Page
    return write(ref first, ref second)
}

// Wrong: one of the two is the first object.
func oneOfTwo(isFirst: bool)->u64
{
    var first, second: Page
    let either = isFirst ? ref first : ref second
    return write(ref first, either)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong at the second turn only.
func laterSame(count: u32)->u64
{
    var first, second: Page
    var at = ref second
    var result: u64
    for _ in count
    {
        result += write(ref first, at)     // swc-expected-error {{strict_err_shared_argument}}
        at     =  ref first
    }

    return result
}

// Wrong: the bytes that end.
func ownBytes()->u64
{
    var page: Page
    page.buffer.add(1)
    return writeView(ref page, page.buffer.toSlice())     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: a part of these bytes.
func partOfBytes()->u64
{
    var page: Page
    page.buffer.add(1)
    page.buffer.add(2)
    let part = page.buffer.toSlice()[1 until 2]
    return writeView(ref page, part)     // swc-expected-error {{strict_err_shared_argument}}
}

// Reads a text after the end.
func writeText(html: *Page, text: string)->u64
    where ends html.buffer
    where html.buffer apart from text
{
    html.buffer.clear()
    return text.count != 0 ? cast(u64, text[0]) : 0
}

// Right: the name does not end.
func otherField()->u64
{
    var page: Page
    page.name.append("a")
    return writeText(ref page, bytesOf(ref page))
}

// Wrong: the clause names both, and the second one shows the buffer.
func secondOfTwo()->u64
{
    var page, other: Page
    page.buffer.add(1)
    return writeAll(ref page, other.buffer.toSlice(), page.buffer.toSlice())     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the other page shows a byte that ends.
func behindTarget()->u64
{
    var page, target: Page
    page.buffer.add(1)
    target.text = ref page.buffer[0]
    return write(ref page, ref target)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the same, two steps away.
func farBehindTarget()->u64
{
    var page, middle, target: Page
    page.buffer.add(1)
    middle.text  = ref page.buffer[0]
    target.other = ref middle
    return write(ref page, ref target)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the other page leads to the one whose buffer ends.
func targetLeadsToIt()->u64
{
    var page, target: Page
    target.other = ref page
    return write(ref page, ref target)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: nothing tells two elements of a list apart.
func elements()->u64
{
    var pages: Array!{Page}
    pages.add({})
    pages.add({})
    return write(ref pages[0], ref pages[1])     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the two indexes can be the same.
func sameElement(index, other: u64)->u64
{
    var pages: Array!{Page}
    pages.add({})
    pages.add({})
    return write(ref pages[index], ref pages[other])     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the object of the interface leads to the page.
func bySink()
{
    var page: Page
    var sink = Sink{page: ref page}
    writeTo(ref page, ref sink)     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: it leads to another page.
func byOtherSink()
{
    var page, other: Page
    var sink = Sink{page: ref other}
    writeTo(ref page, ref sink)
}

// Wrong: the closure captured the page.
func byClosure()->u64
{
    var page: Page
    page.buffer.add(1)
    return writeRun(ref page, func|ref page|() => cast(u64, page.buffer[0]))     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the closure captured the bytes.
func byClosureOfView()->u64
{
    var page: Page
    page.buffer.add(1)
    let view = page.buffer.toSlice()
    return writeRun(ref page, func|view|() => cast(u64, view[0]))     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: it captured a number.
func byClosureOfNumber()->u64
{
    var page: Page
    let count = page.buffer.count
    return writeRun(ref page, func|count|() => count)
}

// Wrong: the value shows the bytes.
func byAny()
{
    var page: Page
    let view = page.buffer.toSlice()
    writeAny(ref page, view)     // swc-expected-error {{strict_err_shared_argument}}
}

// Calls a function that it does not know.
func genericCaller!{T}(first, second: *T, run: func(*T, *T)->u64)->u64 => run(first, second)

// Its body says what it needs, for each type.
func pickOf!{T}(first: *Page, second: *T)->u64 => write(first, second)

// Wrong: the same object twice, and a function whose type does not say what it needs.
func usesGeneric()->u64
{
    var page: Page
    return pickOf(ref page, ref page) + genericCaller(ref page, ref page, ref write)     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_shared_argument}}
}

// Right: the clause of the caller is the one that the call needs.
func relays(html: *Page, target: *Page)->u64
    where ends html.buffer
    where html.buffer apart from target => write(html, target)

// Wrong: this clause does not say that the buffer of the target is apart from the page.
func relaysTurned(html: *Page, target: *Page)->u64
    where ends html.buffer
    where ends target.buffer
    where html.buffer apart from target => write(target, html)     // swc-expected-error {{strict_err_shared_argument}}

// Wrong: another field is apart.
func relaysNarrow(html: *Page, target: *Page)->u64
    where ends html.name
    where ends html.buffer
    where html.name apart from target => write(html, target)     // swc-expected-error {{strict_err_shared_argument}}

// Right: a caller never gives the bytes that end, and a slice of bytes leads to nothing else.
func relaysOne(html: *Page, first, second: [..] const u8)->u64
    where ends html.buffer
    where html.buffer apart from first => writeAll(html, first, second)

// Returns one of the two.
func pick(html: *Page, target: *Page)->*Page
    where ends html.buffer
    where result from html or target
    where html.buffer apart from target
{
    html.buffer.clear()
    return target
}

// Wrong: the result can be the other page.
func endsByResult()->u64
{
    var page, other: Page
    other.buffer.add(1)
    let item  = ref other.buffer[0]
    let found = pick(ref page, ref other)
    found.buffer.clear()
    return deref item     // swc-expected-error {{strict_err_ended_view}}
}

struct Box
{
    #[Swag.View]
    seen: maybe *const u8
    data: Array!{u8}
}

// Reads what a box shows.
func boxed(box: *Box, other: *Box)->u64
    where ends box.data
    where box.data apart from other
{
    box.data.clear()
    return other.seen ? deref other.seen : 0
}

// Wrong: the other box shows the bytes that end.
func boxSelf()->u64
{
    var box, other: Box
    box.data.add(1)
    other.seen = ref box.data[0]
    return boxed(ref box, ref other)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the bytes went with the box.
func boxMoved()->u64
{
    var box, other: Box
    box.data.add(1)
    other.seen = ref box.data[0]
    var moved = #move box
    return boxed(ref moved, ref other)     // swc-expected-error {{strict_err_ended_view}}
}

struct Desk
{
    private
    {
        #[Swag.View]
        page: maybe *Page
    }
}

impl Desk
{
    mtd open(page: *Page)
        where me.page keeps page
    {
        .page = page
    }

    mtd const count()->u64
    {
        let page = .page
        return page ? page.count() : 0
    }
}

// Reads the page of a desk, whose field is private.
func writeDesk(html: *Page, desk: *Desk)->u64
    where ends html.buffer
    where html.buffer apart from desk
{
    html.buffer.clear()
    return desk.count()
}

// Wrong: a private field leads to the page.
func byHidden()->u64
{
    var page: Page
    var desk: Desk
    desk.open(ref page)
    return writeDesk(ref page, ref desk)     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: it leads to another page.
func byOtherHidden()->u64
{
    var page, other: Page
    var desk: Desk
    desk.open(ref other)
    return writeDesk(ref page, ref desk)
}

// Right: nobody else has the page.
internal func deskOfCaller(desk: *Desk)->u64
{
    var page: Page
    return writeDesk(ref page, desk)
}

// Right: the desk is empty.
internal func pageOfCaller(page: *Page)->u64
    where ends page.buffer
{
    var desk: Desk
    return writeDesk(page, ref desk)
}

// Wrong: the desk can show the page.
internal func bothOfCaller(page: *Page, desk: *Desk)->u64
    where ends page.buffer => writeDesk(page, desk)     // swc-expected-error {{strict_err_shared_argument}}
