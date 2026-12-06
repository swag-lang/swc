#global private

#[Swag.ConstExpr, Swag.Safety(.All, false)]
func byteCount(value: maybe [..] const u8)->u64 => value.count

#[Swag.ConstExpr, Swag.Safety(.All, false)]
func coalescedByteCount!{T}(value: T)->u64
{
    return byteCount(value orelse "")
}

#test
{
    let present: maybe string = "abc"
    let absent:  maybe string = null
    Swag.require(coalescedByteCount("abc") == 3)
    Swag.require(coalescedByteCount(present) == 3)
    Swag.require(coalescedByteCount(absent) == 0)
}
