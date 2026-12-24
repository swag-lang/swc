#global private
using Swag

// A value keeps views in a block that it owns, or gives a view of a block that is two addresses away. Both end with
// what they show.

#[Swag.NoInline]
func allocate(size: u64)->*void
{
    var req: AllocatorRequest
    req.size = size
    Swag.getContext().allocator!.alloc(ref req)
    return unwrap req.address
}

#[Swag.NoInline]
func releaseBlock(ptr: *void, size: u64)
{
    var req: AllocatorRequest
    req.address = ptr
    req.size    = size
    Swag.getContext().allocator!.free(ref req)
}

struct Text { bytes: [4] u8 }
impl Text { mtd const view()->string => Swag.makeString(ref .bytes[0], 4) }

struct Views
{
    items:           maybe [*] string
    count, capacity: u64
}

impl Views
{
    mtd opDrop()
    {
        if .items
        {
            releaseBlock(.items, .capacity * #sizeof(string))
        }
    }

    #[Swag.NoInline]
    mtd add(value: string)
    {
        if .count == .capacity
        {
            let capacity = .capacity * 2 + 1
            let items    = cast([*] string, allocate(capacity * #sizeof(string)))
            if .items
            {
                Swag.memcpy(items, .items, .count * #sizeof(string))
                releaseBlock(.items, .capacity * #sizeof(string))
            }

            .items    = items
            .capacity = capacity
        }

        (unwrap .items)[.count] = value
        .count += 1
    }
}

#[Swag.NoInline]
func viewsOf(value: string)->Views
{
    var result: Views
    result.add(value)
    return result
}

func returned()->Views
{
    var text: Text
    var result: Views
    result.add(text.view())
    return result     // swc-expected-error {{sanity_err_borrow_escape}}
}

func forwarded()->Views
{
    var text: Text
    return viewsOf(text.view())     // swc-expected-error {{sanity_err_borrow_escape}}
}

struct Block { data: *u8 }
struct Buffer { first: maybe *Block }

impl Buffer
{
    #[Swag.NoInline]
    mtd open()
    {
        let block = cast(*Block, allocate(#sizeof(Block)))
        block.data = cast(*u8, allocate(4))
        .first     = block
    }

    #[Swag.NoInline]
    mtd release()
    {
        if .first
        {
            let block = .first
            releaseBlock(block.data, 4)
            releaseBlock(block, #sizeof(Block))
            .first = null
        }
    }

    mtd opDrop() => .release()

    #[Swag.NoInline]
    mtd const data()->*u8 => (unwrap .first).data

    // The buffer keeps nothing of what it gives.
    #[Swag.NoInline]
    mtd take()->*u8
    {
        let block  = unwrap .first
        let result = block.data
        releaseBlock(block, #sizeof(Block))
        .first = null
        return result
    }
}

func shown()->*u8
{
    var buffer: Buffer
    buffer.open()
    return buffer.data()     // swc-expected-error {{sanity_err_borrow_escape}}
}

func readLate()->u8
{
    var buffer: Buffer
    buffer.open()
    let data = buffer.data()
    buffer.release()     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return deref data
}

struct Row { data: *u8; size: u64 }

impl Buffer
{
    // Gives another block, after the end of the former one.
    #[Swag.NoInline]
    mtd renew()->Row
    {
        .release()
        .open()
        return Row{(unwrap .first).data, 4}
    }
}

// Each turn takes its own view, and reads no former one.
func readRows(buffer: *Buffer)->u64
{
    var total: u64
    for 3
    {
        let row = buffer.renew()
        deref row.data = 1
        total += row.size * deref row.data
    }

    return total
}

// What was given away is the caller's.
func taken()->*u8
{
    var buffer: Buffer
    buffer.open()
    return buffer.take()
}

// The end of a link does not release what it points to, so closing it is no error for a view.
struct Link { target: maybe *Block }

impl Link
{
    mtd opDrop() { .target = null }

    #[Swag.NoInline]
    mtd close(isLast: bool)
    {
        if .target and isLast
        {
            releaseBlock(.target, #sizeof(Block))
        }

        .target = null
    }
}

func readTarget(link: *Link)->*u8
{
    let target = unwrap link.target
    link.close(false)
    return target.data
}

// A text that lasts can be kept, and so can one of the caller.
func constant()->Views => viewsOf("text")
func given(text: *const Text)->Views => viewsOf(text.view())

#test
{
    let data = taken()
    releaseBlock(data, 4)
    var buffer: Buffer
    Swag.require(readRows(ref buffer) == 12)
    var text: Text
    text.bytes = ['a', 'b', 'c', 'd']
    let views = given(ref text)
    Swag.require((unwrap views.items)[0] == "abcd")
    let other = constant()
    Swag.require((unwrap other.items)[0] == "text")
}
