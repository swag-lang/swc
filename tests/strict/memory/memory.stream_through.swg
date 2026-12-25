#global #[Swag.StrictSafety]
#global private
using Core

// Right: a value that writes through the list that it shows ends the storage of this list, not its own way to the list. It can
// write twice. `Core.ByteStream` is such a value, with bytes to read beside.

struct Stream
{
    #[Swag.View]
    source: [..] const u8
    #[Swag.View]
    target: maybe *Array!{u8}
}

impl Stream
{
    func openWrite(target: *Array!{u8})->Stream
    {
        return Stream{source: [], target}
    }

    mtd write(value: u8)
        where ends .target.buffer
    {
        if .target
        {
            .target.add(value)
        }
    }
}

func writesTwice()->u64
{
    var bytes: Array!{u8}
    var stream = Stream.openWrite(ref bytes)
    stream.write(1)
    stream.write(2)
    return bytes.count
}

// Wrong: the view of the list was taken before the write.
func wrongView()
{
    var bytes: Array!{u8}
    bytes.add(1)
    let view   = bytes.toSlice()
    var stream = Stream.openWrite(ref bytes)
    stream.write(2)
    discard view.count     // swc-expected-error {{strict_err_ended_view}}
}
