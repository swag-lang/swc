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

func cutsABlock(values: [*] u32, count: u64)->u64
{
    let view = values[0 until count]     // swc-expected-error {{strict_err_untrusted_operation}}
    return view.count
}

func cutsPastOne(value: *const u32)->u32
{
    let view = value[0 until 1000]     // swc-expected-error {{strict_err_one_value}}
    return view[500]
}

// The caller only knows that the parameter shows one value: no reason is enough.
#[Swag.Trusted("The caller gives 'count' values")]
func cutsOneAsMany(value: *const u32, count: u64)->u64
{
    let view = value[0 until count]     // swc-expected-error {{strict_err_one_value}}
    return view.count
}

// Right: the type says that there are several values, and the slice of one value has one.
#[Swag.Trusted("The caller gives 'count' values")]
func cutsMany(values: [*] const u32, count: u64, one: *const u32)->u64
{
    return values[0 until count].count + one[0 until 1].count
}

func cutsAField(block: *const Block)->u64
{
    let view = block.data[0 to 1]     // swc-expected-error {{strict_err_untrusted_operation}}
    return view.count
}

func copiesPastTheEnd()->u64
{
    var from = 5_u64
    var into: [2] u64
    Swag.memcpy(ref into, ref from, 8000)     // swc-expected-error {{strict_err_untrusted_operation}}
    return into[0]
}

func fillsWhatItIsTold(count: u64)->u64
{
    var value = 5_u64
    Swag.memset(ref value, 0, count)     // swc-expected-error {{strict_err_untrusted_operation}}
    return value
}

func comparesPastTheEnd(left, right: *const u64)->s32
{
    return Swag.memcmp(left, right, 9)     // swc-expected-error {{strict_err_untrusted_operation}}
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

struct Tail
{
    value: u64
    cells: [3] u32
    last:  u32
}

func passesAField(tail: *Tail)
{
    Swag.memset(ref tail.last, 0, 5)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func passesAnArray(tail: *Tail)
{
    Swag.memset(ref tail.cells, 0, 13)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func passesAnElement(tail: *Tail, values: [..] u32)
{
    Swag.memset(ref values[0], 0, 8)          // swc-expected-error {{strict_err_untrusted_operation}}
    Swag.memset(ref tail.cells[2], 0, 12)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func fillsABlock(block: [*] u32, unknown: *void)
{
    Swag.memset(block, 0, 4)       // swc-expected-error {{strict_err_untrusted_operation}}
    Swag.memset(unknown, 0, 1)     // swc-expected-error {{strict_err_untrusted_operation}}
}

// Right: a field, an array in a struct and an element, each with its own size.
func fillsEachPart(tail: *Tail, values: [..] u32)
{
    Swag.memset(ref tail.last, 0, 4)
    Swag.memset(ref tail.cells, 0, 12)
    Swag.memset(ref values[0], 0, 4)
}

// Right: both values have these bytes.
func copiesWhatIsThere(from: *const u64)->u64
{
    var into: [2] u64
    Swag.memset(ref into, 0, #sizeof(#type [2] u64))
    Swag.memcpy(ref into, from, #sizeof(u64))
    return into[0]
}

// Right: a slice, an array and a text know their bounds.
func cutsWhatIsCounted(values: [..] const u32, text: string)->u64
{
    var here = [1_u32, 2, 3]
    return values[0 until 1].count + here[1 until 3].count + text[0 until 1].count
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
