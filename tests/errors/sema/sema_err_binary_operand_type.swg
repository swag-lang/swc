#global private

struct WhereRestrictedOperator
{
    value: s32
}

impl WhereRestrictedOperator
{
    mtd const opBinary!{op: Swag.Operator}(other: WhereRestrictedOperator)->WhereRestrictedOperator
        where op == .Add
    {
        return WhereRestrictedOperator{.value + other.value}
    }
}

#test
{
    var a: s32
    var b: bool = true
    a = a + b     // swc-expected-error {{sema_err_binary_operand_type}}
}

#test
{
    var bytes: [8] u8
    let bytePtr = cast([*] u8, ref bytes[0])
    let wordPtr = cast([*] u32, ref bytes[4])

    let a = wordPtr - bytePtr     // swc-expected-error {{sema_err_binary_operand_type}}
}

#test
{
    var bytes: [8] u8
    let bytePtr = cast([*] u8, ref bytes[0])
    let wordPtr = cast([*] u32, ref bytes[4])

    let b = bytePtr - wordPtr     // swc-expected-error {{sema_err_binary_operand_type}}
}

#test
{
    let left   = WhereRestrictedOperator{1}
    let right  = WhereRestrictedOperator{2}
    let result = left - right     // swc-expected-error {{sema_err_binary_operand_type}}
}

// A compound operator overloaded for a value, given a pointer: the operator does not apply to the
// pair, and the pointer beside a struct is not read as pointer arithmetic.
struct PointerAccumulator
{
    total: s32
}

impl PointerAccumulator
{
    mtd opAssign!{op: Swag.Operator}(value: s32)
    {
        .total += value
    }
}

#test
{
    var acc:   PointerAccumulator
    var other: PointerAccumulator
    acc += ref other     // swc-expected-error {{sema_err_binary_operand_type}}
}

#test
{
    var acc:    PointerAccumulator
    var number: s32
    acc += ref number     // swc-expected-error {{sema_err_binary_operand_type}}
}

// The remainder of a division needs integers, whether it is folded, computed or assigned.
#test
{
    const C = 3.5_f64 % 2     // swc-expected-error {{sema_err_binary_operand_type}}
}

#test
{
    var x = 3.5_f32
    let y = x % 2     // swc-expected-error {{sema_err_binary_operand_type}}
}

#test
{
    var i = 7_s32
    let y = i % 2.0     // swc-expected-error {{sema_err_binary_operand_type}}
}

#test
{
    var x = 3.5_f64
    x %= 2     // swc-expected-error {{sema_err_binary_operand_type}}
}
