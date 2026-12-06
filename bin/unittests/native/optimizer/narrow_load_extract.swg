#global private

#[Swag.NoInline]
func lowByte(p: *u64)->u64 => deref p & 0xFF
#[Swag.NoInline]
func lowWord(p: *u64)->u64 => deref p & 0xFFFF
#[Swag.NoInline]
func middleByte(p: *u64)->u64 => (deref p >> 16) & 0xFF
#[Swag.NoInline]
func highWord(p: *u64)->u64 => (deref p >> 48) & 0xFFFF
#[Swag.NoInline]
func highDword(p: *u64)->u64 => (deref p >> 32) & 0xFFFFFFFF
#[Swag.NoInline]
func unalignedBits(p: *u64)->u64 => (deref p >> 17) & 0xFF
#[Swag.NoInline]
func shared(p: *u64)->u64
{
    let value = deref p
    return ((value >> 16) & 0xFF) ^ value
}
#[Swag.NoInline]
func sharedShift(p: *u64)->u64
{
    let value = deref p >> 16
    return (value & 0xFF) ^ value
}
#[Swag.NoInline]
func stored(p: *u64)->u64
{
    let value = deref p
    deref p = 0
    return (value >> 16) & 0xFF
}
#[Swag.NoInline]
func compared(p: *u64)->bool => ((deref p >> 16) & 0xFF) == 0

#test
{
    let values = [0_u64, 1, 0xFF, 0x10000, 0xFF0000, 0x8000000000000000, 0xABCDEF0123456789, 0xFFFFFFFFFFFFFFFF]
    for a in values
    {
        var value = a
        Swag.require(lowByte(ref value) == (a & 0xFF))
        Swag.require(lowWord(ref value) == (a & 0xFFFF))
        Swag.require(middleByte(ref value) == ((a >> 16) & 0xFF))
        Swag.require(highWord(ref value) == ((a >> 48) & 0xFFFF))
        Swag.require(highDword(ref value) == (a >> 32))
        Swag.require(unalignedBits(ref value) == ((a >> 17) & 0xFF))
        Swag.require(shared(ref value) == (((a >> 16) & 0xFF) ^ a))
        Swag.require(sharedShift(ref value) == (((a >> 16) & 0xFF) ^ (a >> 16)))
        Swag.require(compared(ref value) == (((a >> 16) & 0xFF) == 0))
        Swag.require(stored(ref value) == ((a >> 16) & 0xFF))
        Swag.require(value == 0)
    }
}
