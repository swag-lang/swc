#global private

struct BinaryIntBox
{
    value: u32
}

impl BinaryIntBox
{
    mtd const opBinary!{op: Swag.Operator}(other: BinaryIntBox)->BinaryIntBox
    {
        return {value: .value + other.value}
    }

    mtd const opBinary!{op: Swag.Operator}(other: u32)->BinaryIntBox
    {
        return {value: .value << other}
    }
}

struct BinaryRightIntBox
{
    value: u32
}

impl BinaryRightIntBox
{
    #[Swag.Commutative]
    mtd const opBinary!{op: Swag.Operator}(other: u32)->BinaryRightIntBox
        where op == .Mul
    {
        return {value: .value * other}
    }
}

struct MissingConstMe
{
    value: u64
}

struct MutatingOtherRef
{
    value: u64
}

struct MutatingOtherPtr
{
    value: u64
}

struct GenericMissingConstMe!{T}
{
    value: T
}

struct IndirectOtherByValue
{
    a: u64
    b: u64
}

func semaTest001()
{
    var lhs = BinaryIntBox{value: 40}
    var rhs = BinaryIntBox{value: 2}
    let sum = lhs + rhs

    #assert(#typeof(sum) == BinaryIntBox)
    #assert(#typeof(sum.value) == u32)
}

func semaTest002()
{
    var value = BinaryIntBox{value: 2}
    let shift = value << 4_u32

    #assert(#typeof(shift) == BinaryIntBox)
    #assert(#typeof(shift.value) == u32)
}

func semaTest003()
{
    var value  = BinaryRightIntBox{value: 5}
    let scaled = 3_u32 * value

    #assert(#typeof(scaled) == BinaryRightIntBox)
    #assert(#typeof(scaled.value) == u32)
}
