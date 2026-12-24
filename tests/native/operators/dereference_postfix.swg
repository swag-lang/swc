#global private

// Read through the postfix dereference
#test
{
    var value = 42_s32
    let p     = ref value
    Swag.require(deref p == 42)
}

// Write through the postfix dereference
#test
{
    var value = 1_s32
    let p     = ref value
    deref p = 7
    Swag.require(value == 7)
}

// Compound assignment through the postfix dereference
#test
{
    var value = 40_s32
    let p     = ref value
    deref p += 2
    Swag.require(value == 42)
}

// Whole struct value read and replace
#test
{
    struct AA
    {
        x: s32
        y: s32
    }

    var st   = AA{x: 1, y: 2}
    let p    = ref st
    var copy = deref p
    #assert(#typeof(copy) == AA)
    Swag.require(copy.x == 1 and copy.y == 2)
    deref p = AA{x: 3, y: 4}
    Swag.require(st.x == 3 and st.y == 4)
}

// The postfix dereference composes left-to-right through a double pointer
#test
{
    var value = 5_s32
    var p     = ref value
    var pp    = ref p
    Swag.require(deref deref pp == 5)
    deref deref pp = 9
    Swag.require(value == 9)
}

// Postfix dereference then index
#test
{
    var arr: [3] s32 = [1, 2, 3]
    let p = ref arr
    Swag.require((deref p)[1] == 2)
    (deref p)[2] = 9
    Swag.require(arr[2] == 9)
}

// 'deref (cast(*T, expr))' reads the pointed storage as a T of the same size
#test
{
    var bits = 0xFFFF_FFFF_u32
    let p    = ref bits
    Swag.require(deref cast(*const s32, p) == -1)
}

// 'deref (cast(*T, expr))' writes through the reinterpreted place
#test
{
    var value = 0_s32
    let p     = ref value
    deref cast(*u32, p) = 0xFFFF_FFFF
    Swag.require(value == -1)
}

// 'deref (cast(*T, expr))' opens a narrower window on the storage (x64 is little-endian)
#test
{
    var value = 0x0102_0304_u32
    let p     = ref value
    Swag.require(deref cast(*const u8, p) == 0x04)
    deref cast(*u8, p) = 0xFF
    Swag.require(value == 0x0102_03FF)
}

// 'deref (cast(*T, expr))' exposes the bit pattern of a float
#test
{
    var f = 1.0_f32
    let p = ref f
    Swag.require(deref cast(*const u32, p) == 0x3F80_0000)
}

// A conversion around 'deref (cast(*T, expr))' converts the T that was read; it never widens the read
// itself. The conversion substitutes the dereference node, so a place typed from the live
// view would answer with the converted type and open an eight-byte window on a four-byte
// object - reading past the storage and returning whatever followed it.
func derefPlaceWidenS32(data: *const void)->s64
{
    return deref cast(*const s32, data)
}

func derefPlaceWidenU32(data: *const void)->u64
{
    return deref cast(*const u32, data)
}

func derefPlaceWidenF32(data: *const void)->f64
{
    return deref cast(*const f32, data)
}

#test
{
    var value: s32 = -7
    Swag.require(derefPlaceWidenS32(ref value) == -7)

    var bits: u32 = 0xFFFF_FFFF
    Swag.require(derefPlaceWidenU32(ref bits) == 0xFFFF_FFFF)

    var single: f32 = 1.5
    Swag.require(derefPlaceWidenF32(ref single) == 1.5)
}

// The same conversion inside the caller's frame, where the neighbouring storage is a known
// value rather than whatever the stack held.
#test
{
    var pair:    [2] s32 = [-7, 0x7FFF_FFFF]
    let p = ref pair[0]
    let widened: s64     = deref cast(*const s32, p)
    Swag.require(widened == -7)
}

struct DerefPlaceReceiver
{
    seen: s64
}

impl DerefPlaceReceiver
{
    #[Swag.Implicit]
    mtd opSet(value: string) { .seen = cast(s64, value.count) }

    mtd opAssign!{op: Swag.Operator}(value: s64)
        where op == .AddAssign
    {
        .seen += value
    }

    mtd record(value: s64) { .seen = value }
}

// A method call on the reinterpreted place receives the place itself as 'me'
#test
{
    var slot: DerefPlaceReceiver
    let p = cast(*void, ref slot)
    (deref cast(*DerefPlaceReceiver, p)).record(11)
    Swag.require(slot.seen == 11)
}

// A member write through the reinterpreted place
#test
{
    var slot: DerefPlaceReceiver
    let p = cast(*void, ref slot)
    (deref cast(*DerefPlaceReceiver, p)).seen = 5
    Swag.require(slot.seen == 5)
}

// An assignment routed through the implicit 'opSet' of the reinterpreted place
#test
{
    var slot: DerefPlaceReceiver
    let p = cast(*void, ref slot)
    deref cast(*DerefPlaceReceiver, p) = "beta"
    Swag.require(slot.seen == 4)
}

// A compound assignment routed through 'opAssign' of the reinterpreted place
#test
{
    var slot: DerefPlaceReceiver
    let p = cast(*void, ref slot)
    deref cast(*DerefPlaceReceiver, p) += 3
    Swag.require(slot.seen == 3)
}
