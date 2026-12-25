#global #[Swag.StrictSafety]
#global private
using Core

// 'ends .target.buffer' says nothing of the other fields of the object: who puts the views in the object answers for what they share.

struct Stream
{
    #[Swag.View]
    source: [..] const u8
    #[Swag.View]
    target: maybe *Array!{u8}
}

impl Stream
{
    mtd write(value: u8)
        where ends .target.buffer
    {
        if .target
        {
            .target.add(value)
        }
    }

    // The object is not read again here: the caller answers for what its fields share.
    mtd writeTwice(value: u8)
        where ends .target.buffer
    {
        .write(value)
        .write(value)
    }
}

// Right: the two fields show two lists.
func twoLists()->u8
{
    var from, into: Array!{u8}
    from.add(1)
    var stream = Stream{source: from.toSlice(), target: ref into}
    stream.write(2)
    stream.writeTwice(3)
    return stream.source[0]
}

// Wrong: the source shows the bytes that the write moves.
func sameList()->u8
{
    var bytes: Array!{u8}
    bytes.add(1)
    var stream = Stream{source: bytes.toSlice(), target: ref bytes}
    stream.write(2)     // swc-expected-error {{strict_err_shared_argument}}
    return bytes.count ? 1 : 0
}

struct Bin
{
    #[Swag.View]
    target: maybe *Array!{u8}
}

impl Bin
{
    mtd fill(bytes: [..] const u8)
        where ends .target.buffer
    {
        if .target
        {
            .target.clear()
            for value in bytes
            {
                .target.add(value)
            }
        }
    }

    mtd refill(bytes: [..] const u8)
        where ends .target
    {
        if .target
        {
            .target.clear()
            for value in bytes
            {
                .target.add(value)
            }
        }
    }
}

// Right: the bytes are those of another list.
func fillsApart()
{
    var from, into: Array!{u8}
    from.add(1)
    var bin = Bin{ref into}
    bin.fill(from.toSlice())
    bin.refill(from.toSlice())
}

// Wrong: the bytes are those that the call ends.
func fillsItself()
{
    var bytes: Array!{u8}
    bytes.add(1)
    var bin = Bin{ref bytes}
    bin.fill(bytes.toSlice())       // swc-expected-error {{strict_err_shared_argument}}
    bin.refill(bytes.toSlice())     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: a function that says no more than its parameters gives a good object.
public func openWrite(target: *Array!{u8})->Stream
    where result from target
{
    return Stream{source: [], target}
}

func writesTwice()->u64
{
    var bytes: Array!{u8}
    var stream = openWrite(ref bytes)
    stream.write(1)
    stream = openWrite(ref bytes)
    stream.write(2)
    return bytes.count
}

// Wrong: the caller cannot know that the two fields show the same bytes.
public func openShared(target: *Array!{u8})->Stream
    where result from target
{
    return Stream{source: target.toSlice(), target}     // swc-expected-error {{strict_err_shared_argument}}
}

public func setsShared(stream: *Stream, target: *Array!{u8})
    where stream keeps target
{
    stream.target = target
    stream.source = target.toSlice()     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: a copy has the two views too.
func copied()
{
    var bytes: Array!{u8}
    bytes.add(1)
    let first  = Stream{source: bytes.toSlice(), target: ref bytes}
    var second = first
    second.write(2)     // swc-expected-error {{strict_err_shared_argument}}
}
