#global private

struct AmbiguousBinaryLeft
{
    value: s32
}

struct AmbiguousBinaryRight
{
    value: s32
}

impl AmbiguousBinaryLeft
{
    mtd const opBinary!{op: Swag.Operator}(other: AmbiguousBinaryRight)->AmbiguousBinaryLeft
    {
        return {value: .value + other.value}
    }
}

impl AmbiguousBinaryRight
{
    mtd const opBinaryRight!{op: Swag.Operator}(other: AmbiguousBinaryLeft)->AmbiguousBinaryRight
    {
        return {value: other.value + .value}
    }
}

#test
{
    var left   = AmbiguousBinaryLeft{value: 1}
    var right  = AmbiguousBinaryRight{value: 2}
    let result = left + right     // swc-expected-error {{sema_err_ambiguous_symbol}}
}
