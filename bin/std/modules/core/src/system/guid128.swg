#global public

using Core.Errors

// Each thread draws identifiers from its own generator, so creation never takes a lock.

tls
{
    private var g_Rng:     Random.MersenneTwister64     // Generator of this thread
    private var g_RngInit: bool     // Whether the generator of this thread is seeded
}

// Stores a 128-bit identifier and creates RFC 4122 version-4 UUID values.
struct Guid128
{
    public readonly using value: union
    {
        bytes: [16] u8     // Byte representation.
        words: [2] u64     // Two-word representation.
    }
}

impl Guid128
{
    private func hexDigit(character: u8)->{ value: u8, valid: bool }
    {
        if character >= '0' and character <= '9'
        {
            return {value: character - '0'_u8, valid: true}
        }

        if character >= 'a' and character <= 'f'
        {
            return {value: character - 'a'_u8 + 10, valid: true}
        }

        if character >= 'A' and character <= 'F'
        {
            return {value: character - 'A'_u8 + 10, valid: true}
        }

        return {value: 0, valid: false}
    }

    // Returns whether both identifiers have the same bits.
    mtd const opEquals(other: Guid128)->bool => .words[0] == other.words[0] and .words[1] == other.words[1]

    // Creates a random RFC 4122 version-4 UUID.
    //
    // The bits come from a per-thread Mersenne Twister seeded from the clocks, MAC address, and
    // process/thread identities: suitable for identities, but predictable, so never a secret or a token.
    func random()->Guid128
    {
        // Seeds this thread's generator on first use from clocks, machine, process, and thread state.
        #[Swag.Inline]
        func initRng()
        {
            if not g_RngInit
            {
                var seed: [5] u64
                seed[0] = Time.monotonicMilliseconds()
                seed[1] = Time.monotonicMicroseconds()
                seed[2] = Hardware.macAddress()
                seed[3] = Env.Process.currentProcessId()
                seed[4] = Env.Process.currentThreadId()
                g_Rng.seedU64(seed)
                g_RngInit = true
            }
        }

        initRng()
        var result: #returntype
        result.words[0] = g_Rng.nextU64()
        result.words[1] = g_Rng.nextU64()
        result.bytes[6] = (result.bytes[6] & 0x0F) | 0x40     // Version 4
        result.bytes[8] = (result.bytes[8] & 0x3F) | 0x80     // RFC 4122 variant
        return result
    }

    // Resets the identifier to its null value.
    mtd clear()
    {
        .words[0], .words[1] = 0
    }

    // Returns whether all bits are zero.
    mtd const isNull()->bool => .words[0] == 0 and .words[1] == 0

    // Writes the canonical lowercase form, `xxxxxxxx-xxxx-Mxxx-Nxxx-xxxxxxxxxxxx`, to the 36 bytes of `result`.
    #[Swag.Safety(.BoundCheck, false)]
    mtd const toString(result: [..] u8)
    {
        Swag.assert(result.count == 36)

        const Tbl = "0123456789abcdef"

        result[0] = Tbl[(.bytes[0] >> 4)]
        result[1] = Tbl[(.bytes[0] & 0xF)]
        result[2] = Tbl[(.bytes[1] >> 4)]
        result[3] = Tbl[(.bytes[1] & 0xF)]
        result[4] = Tbl[(.bytes[2] >> 4)]
        result[5] = Tbl[(.bytes[2] & 0xF)]
        result[6] = Tbl[(.bytes[3] >> 4)]
        result[7] = Tbl[(.bytes[3] & 0xF)]
        result[8] = '-'

        result[9]  = Tbl[(.bytes[4] >> 4)]
        result[10] = Tbl[(.bytes[4] & 0xF)]
        result[11] = Tbl[(.bytes[5] >> 4)]
        result[12] = Tbl[(.bytes[5] & 0xF)]
        result[13] = '-'

        result[14] = Tbl[(.bytes[6] >> 4)]
        result[15] = Tbl[(.bytes[6] & 0xF)]
        result[16] = Tbl[(.bytes[7] >> 4)]
        result[17] = Tbl[(.bytes[7] & 0xF)]
        result[18] = '-'

        result[19] = Tbl[(.bytes[8] >> 4)]
        result[20] = Tbl[(.bytes[8] & 0xF)]
        result[21] = Tbl[(.bytes[9] >> 4)]
        result[22] = Tbl[(.bytes[9] & 0xF)]
        result[23] = '-'

        result[24] = Tbl[(.bytes[10] >> 4)]
        result[25] = Tbl[(.bytes[10] & 0xF)]
        result[26] = Tbl[(.bytes[11] >> 4)]
        result[27] = Tbl[(.bytes[11] & 0xF)]
        result[28] = Tbl[(.bytes[12] >> 4)]
        result[29] = Tbl[(.bytes[12] & 0xF)]
        result[30] = Tbl[(.bytes[13] >> 4)]
        result[31] = Tbl[(.bytes[13] & 0xF)]
        result[32] = Tbl[(.bytes[14] >> 4)]
        result[33] = Tbl[(.bytes[14] & 0xF)]
        result[34] = Tbl[(.bytes[15] >> 4)]
        result[35] = Tbl[(.bytes[15] & 0xF)]
    }

    // Returns the canonical lowercase UUID representation.
    mtd const toString()->String
    {
        var result: #returntype
        result.reserve(36)
        result.length = 36
        .toString(result.toSlice())
        return result
    }

    // Parses the canonical `xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx` form.
    func parse(str: string)->Guid128 fail
    {
        var result: #returntype
        if not tryParse(str, ref result)
        {
            fail InvalidFormatError{"invalid 128-bit identifier"}
        }

        return result
    }

    // Parses the canonical `xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx` form into `result` and returns whether it succeeded.
    //
    // Hexadecimal digits are accepted in either case. `result` is unchanged on failure.
    func tryParse(str: string, result: *Guid128)->bool
    {
        if str.count != 36
        {
            return false
        }

        var parsed: Guid128
        var sourceIndex = 0_u64
        for byteIndex in 16
        {
            if sourceIndex == 8 or sourceIndex == 13 or sourceIndex == 18 or sourceIndex == 23
            {
                if str[sourceIndex] != '-'
                {
                    return false
                }

                sourceIndex += 1
            }

            let {value: high, valid: highValid} = hexDigit(str[sourceIndex])
            let {value: low, valid: lowValid}   = hexDigit(str[sourceIndex + 1])
            if not highValid or not lowValid
            {
                return false
            }

            parsed.bytes[byteIndex] = (high << 4) | low
            sourceIndex += 2
        }

        deref result = parsed
        return true
    }
}

// Formats a [[Core.Guid128]] in its canonical lowercase UUID form.
impl StrConv.IConvert for Guid128
{
    mtd const impl convert(buf: *ConcatBuffer, _: StrConv.ConvertFormat, _: maybe string)
    {
        buf.addBytes(.toString())
    }
}

// Hashes the 16 bytes of a [[Core.Guid128]] with CRC-32, so it can key a hash table or a set.
impl Hash.IHash32 for Guid128
{
    mtd const impl compute()->u32 => Hash.Crc32.compute(Swag.makeSlice(ref .bytes[0], 16))
}
