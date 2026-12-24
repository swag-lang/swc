#global public

struct DepByteSet
{
    public
    {
        values: [4] u8
        count:  u32
    }
}

struct DepSelfBufferSet
{
    public
    {
        buffer:  maybe [*] u8
        count:   u32
        storage: [4] u8
    }
}

impl DepByteSet
{
    #[Swag.NoInline]
    mtd const contains(value: u8)->bool
    {
        return depContains(values, count, value)
    }
}

impl DepSelfBufferSet
{
    mtd opPostMove()
    {
        if buffer
        {
            buffer = cast([*] u8, ref storage[0])
        }
    }

    mtd opPostCopy()
    {
        if buffer
        {
            buffer = cast([*] u8, ref storage[0])
        }
    }

    #[Swag.NoInline]
    mtd const toSlice()->[..] const u8
    {
        Swag.assert(buffer == cast([*] u8, ref storage[0]))
        return Swag.makeSlice(buffer, count)
    }

    #[Swag.NoInline]
    mtd const contains(value: u8)->bool
    {
        Swag.assert(buffer == cast([*] u8, ref storage[0]))
        return depContains(.toSlice(), count, value)
    }

    #[Swag.NoInline]
    mtd const containsViaGeneric(value: u8)->bool
    {
        Swag.assert(buffer == cast([*] u8, ref storage[0]))
        return depContainsGeneric(.toSlice(), count, value)
    }
}

#[Swag.NoInline]
func depMakeSelfBufferSet(a: u8, b: u8, c: u8, d: u8, count: u32)->DepSelfBufferSet
{
    var result: #returntype
    result.storage = [a, b, c, d]
    result.buffer  = cast([*] u8, ref result.storage[0])
    result.count   = count
    return result
}

#[Swag.NoInline]
func depContains(values: [..] const u8, count: u32, value: u8)->bool
{
    for i in count
    {
        if values[i] == value
        {
            return true
        }
    }

    return false
}

#[Swag.NoInline]
func depContainsGeneric!{T}(values: [..] const T, count: u32, value: T)->bool
{
    for i in count
    {
        if values[i] == value
        {
            return true
        }
    }

    return false
}

impl DepByteSet
{
    #[Swag.NoInline]
    mtd const containsViaGeneric(value: u8)->bool
    {
        return depContainsGeneric(values, count, value)
    }
}

#[Swag.NoInline]
func depInvokeUnary(value: u8, cb: func||(u8)->bool)->bool
{
    return cb(value)
}

#[Swag.NoInline]
func depInvokeGeneric!{T}(value: T, cb: func||(T)->bool)->bool
{
    return cb(value)
}

#[Swag.NoInline]
func depAllOf!{T}(values: [..] const T, cb: func||(T)->bool)->bool
{
    for v in values
    {
        if not cb(v)
        {
            return false
        }
    }

    return true
}
