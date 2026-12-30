#global private
#global #[Swag.Safety(.Overflow, false)]

#[Swag.NoInline]
func sumBytes(values: [*] const u8, count: u64, total: u32)->u32
{
    var result = total
    for index in count
    {
        result += values[index + 1]
    }
    return result
}

#[Swag.NoInline]
func sumWords(values: [*] const u32, count: u64, total: u64)->u64
{
    var result = total
    for index in count
    {
        result += values[index]
    }
    return result
}

#[Swag.NoInline]
func sumQwords(values: [*] const u64, count: u64, total: u64)->u64
{
    var result = total
    for index in count
    {
        result += values[index]
    }
    return result
}

#[Swag.NoInline]
func sumSignedBytes(values: [*] const u8, origin, count: s32, total: u32)->u32
{
    var result = total
    for index in count
    {
        result += values[origin + index]
    }
    return result
}

#test
{
    var bytes:  [66] u8
    var words:  [65] u32
    var qwords: [65] u64
    for index in cast(u32, words.count)
    {
        bytes[index + 1] = cast(u8, index * 19 + 11)
        words[index]     = 0xFFFF_FFFF_u32 - cast(u32, index * 97)
        qwords[index]    = 0xFFFF_FFFF_FFFF_0000_u64 + index * 997
    }

    const ByteSeed = 0xFFFF_FFE0_u32
    const WordSeed = 0xFFFF_FFFF_FFFF_FFE0_u64
    var byteSum  = ByteSeed
    var wordSum  = WordSeed
    var qwordSum = WordSeed
    for count in words.count + 1
    {
        Swag.require(sumBytes(ref bytes[0], count, ByteSeed) == byteSum)
        Swag.require(sumWords(ref words[0], count, WordSeed) == wordSum)
        Swag.require(sumQwords(ref qwords[0], count, WordSeed) == qwordSum)
        if count < words.count
        {
            byteSum  += bytes[count + 1]
            wordSum  += words[count]
            qwordSum += qwords[count]
        }
    }
}

#test
{
    var bytes: [129] u8
    for ref value, index in bytes
    {
        deref value = cast(u8, index * 29 + 17)
    }

    const Seed = 0xFFFF_FFF0_u32
    let center = ref bytes[48]
    for origin in -16_s32 until 17
    {
        Swag.require(sumSignedBytes(center, origin, 0, Seed) == Seed)
        var expected = Seed
        for count in 65_s32
        {
            Swag.require(sumSignedBytes(center, origin, count, Seed) == expected)
            expected += bytes[48 + origin + count]
        }
    }
}
