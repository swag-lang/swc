#global private

#[Swag.Strict]
alias DereferenceStrictAAPtr = *DereferenceStrictAA

struct DereferenceStrictAA
{
    x: s32
}

// Dereference typed pointer to struct
#test
{
    struct AA
    {
        x: s32
    }

    var st: AA
    var v:  *AA = ref st
    var v1      = deref v
    #assert(#typeof(v1) == AA)
    Swag.require(v1.x == 0)
}

// Dereference strict alias pointer
#test
{
    var st = DereferenceStrictAA{x: 12}
    let v  = cast(DereferenceStrictAAPtr, ref st)
    var v1 = deref v
    #assert(#typeof(v1) == DereferenceStrictAA)
    Swag.require(v1.x == 12)
}

// Member access through strict alias pointer
#test
{
    var st = DereferenceStrictAA{x: 19}
    let v  = cast(DereferenceStrictAAPtr, ref st)
    Swag.require(v.x == 19)
}

// Member write through strict alias pointer
#test
{
    var st = DereferenceStrictAA{x: 23}
    let v  = cast(DereferenceStrictAAPtr, ref st)
    v.x = 31
    Swag.require(st.x == 31)
}

// Dereference const pointer to struct
#test
{
    struct AA
    {
        x: s32
    }

    var st: AA
    var v:  *const AA = ref st
    var v1 = deref v
    #assert(#typeof(v1) == AA)
    Swag.require(v1.x == 0)
}

// Dereference inferred pointer type
#test
{
    struct AA
    {
        x: s32
    }

    var st: AA
    var v  = ref st
    var v1 = deref v
    #assert(#typeof(v) == *AA)
    #assert(#typeof(v1) == AA)
    Swag.require(v1.x == 0)
}

// Dereference double pointer
#test
{
    struct AA
    {
        x: s32
    }

    var st: AA
    var v:  *AA = ref st
    var pp      = ref v
    var v1      = deref pp
    #assert(#typeof(pp) == **AA)
    #assert(#typeof(v1) == *AA)
    Swag.require(v1 == v)
}

// Dereference address-of expression directly
#test
{
    struct AA
    {
        x: s32
    }

    var st: AA
    var v1 = deref (ref st)
    #assert(#typeof(v1) == AA)
    Swag.require(v1.x == 0)
}
