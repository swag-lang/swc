#global private

#[Swag.NoInline]
func byte64(p: [*]s8, i: u64)->s64 => p[i]
#[Swag.NoInline]
func byte32(p: [*]s8, i: u64)->s32 => p[i]
#[Swag.NoInline]
func word64(p: [*]s16, i: u64)->s64 => p[i]
#[Swag.NoInline]
func word32(p: [*]s16, i: u64)->s32 => p[i]
#[Swag.NoInline]
func offset(p: [*]s16, i: u64)->s64 => p[i + 65]
#[Swag.NoInline]
func shared(p: [*]s16, i: u64)->s64
{
    let value = p[i]
    return cast(s64, value) + cast(s64, (value < 0 ? -1 : 1))
}
#[Swag.NoInline]
func stored(p: [*]s16, i: u64)->s64
{
    let value = p[i]
    p[i] = 19
    return value
}
#[Swag.NoInline]
func sum(p: [*]s8, count: u64)->s64
{
    var result = 0_s64
    for i in 0 until count
    {
        result += p[i]
    }
    return result
}

#test
{
    var bytes = [-128_s8, -1, 0, 1, 127]
    var words = [-32768_s16, -1, 0, 1, 32767]
    var displaced: [70]s16
    for i in 5_u64
    {
        Swag.require(byte64(ref bytes[0], i) == bytes[i])
        Swag.require(byte32(ref bytes[0], i) == bytes[i])
        Swag.require(word64(ref words[0], i) == words[i])
        Swag.require(word32(ref words[0], i) == words[i])
        displaced[i + 65] = words[i]
        Swag.require(offset(ref displaced[0], i) == words[i])
        Swag.require(shared(ref words[0], i) == cast(s64, words[i]) + (words[i] < 0 ? -1 : 1))
        let before = words[i]
        Swag.require(stored(ref words[0], i) == before)
        Swag.require(words[i] == 19)
    }
    Swag.require(sum(ref bytes[0], 0) == 0)
    Swag.require(sum(ref bytes[0], 5) == -1)
}
