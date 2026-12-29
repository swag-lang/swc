#global #[Swag.StrictSafety]
#global public
using Core

// An object that a call gives after `ends any` is not one that the call ended, even where it can have a view of itself.

struct Node
{
    value: u64
}

struct Buffer
{
    first: Node
    #[Swag.View]
    last:  maybe *Node
}

struct Writer
{
    #[Swag.View]
    buffer: maybe *Buffer
    count:  u64
}

func create(name: string)->Writer
{
    discard name
    var result: Writer
    return result
}

func endBuffers()
    where ends any Buffer {}

impl Writer
{
    mtd const size()->u64 => .count

    mtd finish()
        where ends any Buffer {}
}

func readBefore(name: string)->u64
    where ends any Buffer
{
    var writer = create(name)
    endBuffers()
    return writer.size()     // swc-expected-error {{strict_err_ended_view}}
}

func viewInsideTakenBefore(name: string)->u64
    where ends any Buffer
{
    var writer = create(name)
    if let buffer = writer.buffer
    {
        if let last = buffer.last
        {
            endBuffers()
            return last.value     // swc-expected-error {{strict_err_ended_view}}
        }
    }

    return 0
}

func behindTheEndedOne(name: string)->u64
    where ends any Buffer
{
    var writer = create(name)
    if let buffer = writer.buffer
    {
        endBuffers()
        if let last = buffer.last     // swc-expected-error {{strict_err_ended_view}}
        {
            return last.value
        }
    }

    return 0
}

// Right: the second writer comes after the end.
func madeAfter(name: string)->u64
    where ends any Buffer
{
    var writer = create(name)
    discard writer.size()
    endBuffers()
    var other = create(name)
    return other.size()
}

// Right: the same after an end that a method of the first writer makes.
func madeAfterMethod(name: string)->u64
    where ends any Buffer
{
    var writer = create(name)
    writer.finish()
    var other = create(name)
    return other.size()
}
