#global #[Swag.StrictSafety]
#global private
using Core

// An address without a bound can be moved and kept. What is refused is the element that it leads to, read here or given to something that
// trusts it.

struct Block
{
    #[Swag.View]
    data:  [*] u32
    count: u64
}

func reads(value: *u32)->u32 => deref value

func readsAField(block: *const Block)->u32
{
    return block.data[0]     // swc-expected-error {{strict_err_untrusted_operation}}
}

func readsAfterTheMove(values: [*] const u32)->u32
{
    var cursor = values
    cursor += 1
    return deref cursor     // swc-expected-error {{strict_err_untrusted_operation}}
}

func givesOne(values: [*] u32)->u32
{
    return reads(values)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func returnsOne(values: [*] u32)->*u32
{
    return values + 1     // swc-expected-error {{strict_err_untrusted_operation}}
}

func countsByHand(values: [*] u32, count: u64)->u64
{
    let view = Swag.makeSlice(values, count)     // swc-expected-error {{strict_err_untrusted_operation}}
    return view.count
}

func readsAFlag(bytes: *const u8)->bool
{
    return deref cast(*const bool, bytes)     // swc-expected-error {{strict_err_untrusted_operation}}
}

// Right: the address of a place that is there.
func readsHere()->u32
{
    var values = [1_u32, 2, 3]
    return reads(ref values[1])
}

// Right: the bytes of a number, one by one.
func firstByte(value: *const u32)->u8 => deref cast(*const u8, value)

// Right: the cursor is moved and given back, and nothing reads it.
func movesOn(values: [*] const u32, count: u64)->[*] const u32
{
    var cursor = values
    cursor += count
    return cursor
}
