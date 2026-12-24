#global private

#test
{
    func postfixDerefRead()->s32
    {
        var value = 42_s32
        let p     = ref value
        return deref p
    }
    const V = #run postfixDerefRead()
    #assert(V == 42)
}

#test
{
    func postfixDerefWrite()->s32
    {
        var value = 1_s32
        let p     = ref value
        deref p = 7
        return value
    }
    const V = #run postfixDerefWrite()
    #assert(V == 7)
}

#test
{
    func postfixDerefChain()->s32
    {
        var value = 5_s32
        var p     = ref value
        var pp    = ref p
        deref deref pp += 4
        return deref deref pp
    }
    const V = #run postfixDerefChain()
    #assert(V == 9)
}

#test
{
    func derefCastRead()->s32
    {
        var bits = 0xFFFF_FFFF_u32
        let p    = ref bits
        return deref cast(*const s32, p)
    }
    const V = #run derefCastRead()
    #assert(V == -1)
}

#test
{
    func derefCastWrite()->u32
    {
        var value = 0x0102_0304_u32
        let p     = ref value
        deref cast(*u8, p) = 0xFF
        return value
    }
    const V = #run derefCastWrite()
    #assert(V == 0x0102_03FF_u32)
}

struct DerefPlaceReceiver
{
    seen: s64
}

impl DerefPlaceReceiver
{
    #[Swag.Implicit]
    mtd opSet(value: string) { .seen = cast(s64, value.count) }

    mtd record(value: s64) { .seen = value }
}

#test
{
    func derefCastMethodReceiver()->s64
    {
        var slot: DerefPlaceReceiver
        let p = cast(*void, ref slot)
        (deref cast(*DerefPlaceReceiver, p)).record(11)
        return slot.seen
    }
    const V = #run derefCastMethodReceiver()
    #assert(V == 11)
}

#test
{
    func derefCastOpSetReceiver()->s64
    {
        var slot: DerefPlaceReceiver
        let p = cast(*void, ref slot)
        deref cast(*DerefPlaceReceiver, p) = "beta"
        return slot.seen
    }
    const V = #run derefCastOpSetReceiver()
    #assert(V == 4)
}
