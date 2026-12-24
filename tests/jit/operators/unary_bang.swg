#global private

#test
{
    func unaryBangBool(a: bool)->bool { return not a }
    const V0 = #run unaryBangBool(true)
    const V1 = #run unaryBangBool(false)
    #assert(not V0)
    #assert(V1)
}

#test
{
    func unaryBangInt(a: s32)->bool { return not a }
    const V0 = #run unaryBangInt(0)
    const V1 = #run unaryBangInt(1)
    #assert(V0)
    #assert(not V1)
}

#test
{
    func unaryBangBad(a: [2] s32)->bool { return not a }     // swc-expected-error {{sema_err_unary_operand_type}}
}

#test
{
    func unaryBangPointer(a: maybe *void)->bool { return not a }
    const V0 = #run unaryBangPointer(null)
    const V1 = #run unaryBangPointer(cast(*void, 0x1000_u64))
    #assert(V0)
    #assert(not V1)
}

#test
{
    func unaryBangBang(a: s32)->bool { return not (not a) }
    const V0 = #run unaryBangBang(0)
    const V1 = #run unaryBangBang(12)
    #assert(not V0)
    #assert(V1)
}

// Truthiness of a value wrapped in an implicit bool cast must test the full value width.
// The implicit cast substitute is not visited by codegen: consumers read the operand payload,
// and the payload type must stay the value's real type (a pointer whose address has a zero low
// byte was wrongly seen as null when the compare width collapsed to 8 bits).
#test
{
    var buf: [512] u8
    var p:   maybe [*] const u8 = ref buf[0]
    p = unwrap p + (256 - (cast(u64, p) & 0xFF))     // force the address low byte to 0
    Swag.require((cast(u64, p) & 0xFF) == 0)

    // through .buffer (the original Swag.print swallowed-strings repro)
    let s: maybe string = Swag.makeString(p, 1)
    if not s.buffer
    {
        Swag.require(false)
    }

    // raw pointer under unary bang
    if not p
    {
        Swag.require(false)
    }

    // raw pointer as a logical operand
    var ok = false
    if p and true
    {
        ok = true
    }
    Swag.require(ok)

    // integer with a zero low byte (256) under unary bang, from a runtime source
    let x = cast(s64, ((cast(u64, p) & 0xFF) + 256))
    if not x
    {
        Swag.require(false)
    }
    if not (-x)
    {
        Swag.require(false)
    }
}
