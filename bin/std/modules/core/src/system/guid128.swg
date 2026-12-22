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
    // Position of each byte in the canonical form, which has a dash after the bytes 3, 5, 7 and 9.
    private const DigitOffsets: [16] u8 = [0, 2, 4, 6, 9, 11, 14, 16, 19, 21, 24, 26, 28, 30, 32, 34]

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

        result[8], result[13], result[18], result[23] = '-'_u8
        for byte, index in .bytes
        {
            let offset = DigitOffsets[index]
            result[offset]     = Tbl[byte >> 4]
            result[offset + 1] = Tbl[byte & 0xF]
        }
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
        if str.count != 36 or str[8] != '-' or str[13] != '-' or str[18] != '-' or str[23] != '-'
        {
            return false
        }

        var parsed: Guid128
        for index in 16
        {
            let offset = DigitOffsets[index]
            let high   = Latin1.hexValue(str[offset])
            let low    = Latin1.hexValue(str[offset + 1])
            if high == 0xFF or low == 0xFF
            {
                return false
            }

            parsed.bytes[index] = (high << 4) | low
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
