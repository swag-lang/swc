#global #[Swag.StrictSafety]
#global private
using Core

// The functions of 'Core.Memory' that take a number of bytes believe their caller, so the call needs a proof: a constant that fits in what the
// address shows, or slices, whose counts are known.

struct Header
{
    size:  u32
    kind:  u32
    parts: [4] u16
}

struct Packet
{
    header: Header
    bytes:  Array!{u8}
}

func clearsPastOne()->u8
{
    var value: u8
    Memory.set(ref value, 7, 8000)     // swc-expected-error {{strict_err_untrusted_operation}}
    return value
}

func clearsPastField(packet: *Packet)
{
    Memory.clear(ref packet.header.size, #sizeof(Header))     // swc-expected-error {{strict_err_untrusted_operation}}
}

func copiesAsAsked(target: *Header, bytes: [..] const u8, count: u64)
{
    Memory.copy(target, bytes.buffer, count)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func copiesFromBlock(target: *Header, bytes: [..] const u8)
{
    Memory.copy(target, bytes.buffer, #sizeof(Header))     // swc-expected-error {{strict_err_untrusted_operation}}
}

func movesAsAsked(bytes: [..] u8, at, count: u64)
{
    Memory.copyOverlapping(bytes.buffer, ref bytes[at], count)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func comparesAsAsked(left, right: [..] const u8, count: u64)->bool
{
    return Memory.compare(left.buffer, right.buffer, count) == 0     // swc-expected-error {{strict_err_untrusted_operation}}
}

func copiesByName(target, source: *Header, count: u64)
{
    Memory.copy(size: count, source: source, destination: target)     // swc-expected-error {{strict_err_untrusted_operation}}
}

// The hidden list would lose what it owns.
func clearsOwner(packet: *Packet)
{
    Memory.clear(packet, #sizeof(Packet))     // swc-expected-error {{strict_err_untrusted_operation}}
}

// Right: the size is the one of what the address shows.
func clearsWhole(packet: *Packet)
{
    Memory.clear(ref packet.header.parts, 8)
}

func copiesWhole(target, source: *Header)
{
    Memory.copy(ref target.parts, ref source.parts, #sizeof(#type [4] u16))
}

func copiesWholeByName(target, source: *Header)
{
    Memory.copy(size: 4, source: ref source.size, destination: ref target.size)
}

// Right: the counts come with the slices.
func copiesSlices(packet: *Packet, bytes: [..] const u8, at: u64)
{
    let target = packet.bytes.toSlice()
    Slice.copy(target[at until at + bytes.count], bytes)
    Slice.clear(target[until at])
}

// Right: somebody says why.
func copiesTrusted(target: *Header, bytes: [..] const u8)
{
    if bytes.count >= #sizeof(Header)
    {
        #[Swag.Trusted("The test above proves the size, and a header only has numbers")]
        {
            Memory.copy(target, bytes.buffer, #sizeof(Header))
        }
    }
}

// Right: a function of another place with the same name takes what its signature says.
func clear(values: [..] u8, count: u64) => Slice.clear(values[until count])

func clearsMine(values: [..] u8) => clear(values, 1)
