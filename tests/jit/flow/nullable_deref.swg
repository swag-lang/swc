#global private

// Dereferencing a '?' pointer now requires a proof at the use site: a
// dominating null test (flow narrowing), a '!' assertion, or a '?.'
// guarded access. This file exercises the three sanctioned routes at runtime;
// the rejected unguarded forms live in errors/sema/sema_err_nullable_use_site.swg.

struct NullableDerefNode
{
    value: s32
}

impl NullableDerefNode
{
    mtd bump()->s32
    {
        .value += 1
        return .value
    }
}

func nullableDerefNarrowed(n: maybe *NullableDerefNode, skip: bool)->s32
{
    if skip or n == null
    {
        return 0
    }
    return n.bump()
}

func nullableDerefAsserted(n: maybe *NullableDerefNode, skip: bool)->s32
{
    if skip
    {
        return 0
    }
    return n!.bump()
}

func nullableDerefOptional(n: maybe *NullableDerefNode)->s32
{
    return n?.bump() orelse 0
}

#test
{
    var node = NullableDerefNode{value: 41}
    Swag.require(nullableDerefNarrowed(ref node, false) == 42)
    Swag.require(node.value == 42)
    Swag.require(nullableDerefNarrowed(ref node, true) == 0)
    Swag.require(nullableDerefAsserted(ref node, false) == 43)
    Swag.require(nullableDerefOptional(ref node) == 44)
    Swag.require(nullableDerefOptional(null) == 0)
    Swag.require(node.value == 44)
}
