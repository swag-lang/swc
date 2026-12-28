//! Format: WavPack residuals.
//! Supported: The adaptive Golomb codes of lossless and hybrid blocks, runs of zeros, and the logarithmic values of block state.
//! Not supported: The correction bits of hybrid files, which are in a second file.
//! Role: This file reads the residual of every sample of a block.
//
#global #[Swag.StrictSafety]
#global namespace WavPack
#global internal

using Core, Core.Errors

private const ExpTable: [256] u16 = #run
{
    var result: [256] u16
    for index in 256
    {
        result[index] = cast(u16, Math.round((Math.pow(2.0_f64, cast(f64, index) / 256.0) - 1) * 256.0))
    }

    return result
}

private const LogTable: [256] u16 = #run
{
    var result: [256] u16
    for index in 256
    {
        result[index] = cast(u16, Math.round(Math.log2(1.0_f64 + cast(f64, index) / 256.0) * 256.0))
    }

    return result
}

// Returns the value whose logarithm, with eight fractional bits, is `log`.
#[Swag.Safety(.Overflow, false)]
func expSigned(log: s32)->s32
{
    let size  = cast #bit(u32, log < 0 ? -log : log)
    let value = cast(u32, ExpTable[size & 0xFF]) | 0x100
    let scale = size >> 8
    let whole = cast #bit(s32, scale <= 9 ? value >> (9 - scale) : value << ((scale - 9) & 31))
    return log < 0 ? -whole : whole
}

// Returns the logarithm of `value` with eight fractional bits.
#[Swag.Safety(.Overflow, false)]
func logUnsigned(value: u32)->u32
{
    let rounded  = value + (value >> 9)
    let bits     = rounded ? Math.bitWidth(rounded) : 0
    let mantissa = bits <= 9 ? rounded << (9 - bits) : rounded >> (bits - 9)
    return (bits << 8) + LogTable[mantissa & 0xFF]
}

// Reads bits from the lowest of every byte up. Bits past the end are zeros.
struct BitReader
{
    bytes:    [..] const u8 = []
    position: u64     // Next byte to load. It counts on past the end.
    cache:    u64
    count:    u32     // Loaded bits not read yet.
}

impl BitReader
{
    func open(bytes: [..] const u8)->BitReader => BitReader{bytes: bytes}

    // Whether more bits were read than there are.
    mtd const overrun()->bool => .position * 8 > (.bytes).count * 8 + .count

    // Loads at least 33 bits.
    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd refill()
    {
        if .count >= 33
        {
            return
        }

        if .position + 4 <= (.bytes).count
        {
            .cache    |= cast(u64, Math.readLittleEndian!{u32}(.bytes, .position)) << .count
            .position += 4
            .count    += 32
        }

        while .count < 33
        {
            if .position < (.bytes).count
            {
                .cache |= cast(u64, .bytes[.position]) << .count
            }

            .position += 1
            .count    += 8
        }
    }

    #[Swag.Inline]
    mtd drop(bits: u32)
    {
        .cache >>= bits
        .count -= bits
    }

    // Reads up to 32 bits.
    #[Swag.Inline]
    mtd get(bits: u32)->u32
    {
        .refill()
        let result = cast(u32, .cache & ((1_u64 << bits) - 1))
        .drop(bits)
        return result
    }

    // Counts ones up to `limit`, at most 33, and passes over the zero that ends them.
    #[Swag.Inline]
    mtd getOnes(limit: u32)->u32
    {
        .refill()
        let ones = Math.min(cast(u32, Swag.trailingZeros(~.cache)), limit)
        .drop(ones < limit ? ones + 1 : ones)
        return ones
    }

    // Reads a number whose length the ones before it state. `isBroken` is set when it is too long.
    mtd getCounted(isBroken: *bool)->u32
    {
        let length = .getOnes(33)
        if length < 2
        {
            return length
        }

        if length == 33
        {
            deref isBroken = true
            return 0
        }

        return .get(length - 1) | (1_u32 << (length - 1))
    }

    // Reads a number from zero to `last`, of which the smallest take one bit less.
    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd getBelow(last: u32)->u32
    {
        if not last
        {
            return 0
        }

        let bits   = Math.bitWidth(last)
        let extras = cast(u32, (1_u64 << bits) - last - 1)
        let code   = .get(bits - 1)
        return code < extras ? code : code * 2 - extras + .get(1)
    }
}

// The three medians that follow the size of one channel's residuals.
private struct Channel
{
    medians:    [3] u32
    slowLevel:  u32     // Running logarithm of the residuals, which a hybrid block spends its bits by.
    errorLimit: u32     // Largest error a hybrid block leaves in a residual.
}

private impl Channel
{
    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd const median(index: u32)->u32 => (.medians[index] >> 4) + 1

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd raise(index: u32)
    {
        let divisor = 128_u32 >> index
        .medians[index] += ((.medians[index] + divisor) / divisor) * 5
    }

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd lower(index: u32)
    {
        let divisor = 128_u32 >> index
        .medians[index] -= ((.medians[index] + (divisor - 2)) / divisor) * 2
    }

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd decaySlowLevel()
    {
        .slowLevel -= (.slowLevel + 128) >> 8
    }

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd const slowLog()->s32 => cast #bit(s32, (.slowLevel + 128) >> 8)
}

struct WordReader
{
    bits:         BitReader
    channels:     [2] Channel
    flags:        u32
    isMono:       bool
    zeros:        u32     // Zeros left of a run, with the one being read.
    holdsOne:     bool
    holdsZero:    bool
    isHybridOld:  bool     // A block of the first version, which also states its last errors.
    isBroken:     bool     // A code no writer makes was read.
    bitrate:      [2] u32
    bitrateDelta: [2] u32
}

func readUnsigned16(data: [..] const u8, index: u64)->s32 => cast(s32, data[index * 2]) | (cast(s32, data[index * 2 + 1]) << 8)

func readSigned16(data: [..] const u8, index: u64)->s32
{
    let value = readUnsigned16(data, index)
    return value >= 0x8000 ? value - 0x10000 : value
}

impl WordReader
{
    mtd readMedians(data: [..] const u8) fail
    {
        let count = .isMono ? 3_u32 : 6
        if data.count != cast(u64, count) * 2
        {
            fail InvalidFormatError{"WavPack entropy state has an invalid size"}
        }

        for index in count
        {
            .channels[index / 3].medians[index % 3] = cast #bit(u32, expSigned(readUnsigned16(data, index)))
        }
    }

    mtd readProfile(data: [..] const u8) fail
    {
        let channels = .isMono ? 1_u64 : 2
        let hasLevel = (.flags & FlagHybridBitrate) != 0
        let base     = hasLevel ? channels : 0
        let hasDelta = data.count == (base + channels * 2) * 2
        if not hasDelta and data.count != (base + channels) * 2
        {
            fail InvalidFormatError{"WavPack hybrid profile has an invalid size"}
        }

        for index in channels
        {
            if hasLevel
            {
                .channels[index].slowLevel = cast #bit(u32, expSigned(readUnsigned16(data, index)))
            }

            .bitrate[index]      = cast(u32, readUnsigned16(data, base + index)) << 16
            .bitrateDelta[index] = hasDelta ? cast #bit(u32, expSigned(readSigned16(data, base + channels + index))) : 0
        }
    }

    // Sets how far from its true value the next residual of every channel may be.
    #[Swag.Safety(.Overflow, false)]
    private mtd updateErrorLimits()
    {
        let count = .isMono ? 1_u32 : 2
        var rates: [2] s32
        for index in count
        {
            .bitrate[index] += .bitrateDelta[index]
            rates[index]    = cast #bit(s32, .bitrate[index]) >> 16
        }

        if (.flags & FlagHybridBitrate) == 0
        {
            for index in count
            {
                .channels[index].errorLimit = cast #bit(u32, expSigned(rates[index]))
            }

            return
        }

        if (.flags & FlagHybridBalance) != 0 and count == 2
        {
            // The rates are then the mean of the two channels, and what their levels ask for.
            let mean    = rates[0]
            let balance = (.channels[1].slowLog() - .channels[0].slowLog() + rates[1] + 1) >> 1
            if balance > mean
            {
                rates[0] = 0
                rates[1] = mean * 2
            }
            else if -balance > mean
            {
                rates[0] = mean * 2
                rates[1] = 0
            }
            else
            {
                rates[0] = mean - balance
                rates[1] = mean + balance
            }
        }

        for index in count
        {
            let excess = .channels[index].slowLog() - rates[index]
            .channels[index].errorLimit = excess > -0x100 ? cast #bit(u32, expSigned(excess + 0x100)) : 0
        }
    }

    // Reads how many median ranges the next residual lies beyond. Two of them share one code.
    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    private mtd readRange()->u32
    {
        const Limit = 16_u32
        if .holdsZero
        {
            .holdsZero = false
            return 0
        }

        var ones = .bits.getOnes(Limit + 1)
        if ones >= Limit
        {
            if ones > Limit
            {
                .isBroken = true
                return 0
            }

            ones = .bits.getCounted(ref .isBroken) + Limit
        }

        let carried = .holdsOne ? 1_u32 : 0
        .holdsOne  = (ones & 1) != 0
        .holdsZero = not .holdsOne
        return (ones >> 1) + carried
    }

    // Returns the next residual of channel `index`.
    #[Swag.Safety(.Overflow, false)]
    mtd next(index: u32)->s32
    {
        let channel = ref .channels[index]
        if .channels[0].medians[0] < 2 and
           .channels[1].medians[0] < 2 and
           not .holdsZero and
           not .holdsOne
        {
            // Silence is stated as a count of zeros.
            if .zeros
            {
                .zeros -= 1
            }
            else
            {
                .zeros = .bits.getCounted(ref .isBroken)
                if .zeros
                {
                    for median in 3
                    {
                        .channels[0].medians[median] = 0
                        .channels[1].medians[median] = 0
                    }
                }
            }

            if .zeros
            {
                channel.decaySlowLevel()
                return 0
            }
        }

        let range = .readRange()
        if (.flags & FlagHybrid) != 0 and not index
        {
            .updateErrorLimits()
        }

        var low  = 0_u32
        var size = channel.median(0)
        if not range
        {
            channel.lower(0)
        }
        else
        {
            low = size
            channel.raise(0)
            size = channel.median(1)
            if range == 1
            {
                channel.lower(1)
            }
            else
            {
                low += size
                channel.raise(1)
                size = channel.median(2)
                if range == 2
                {
                    channel.lower(2)
                }
                else
                {
                    low += (range - 2) * size
                    channel.raise(2)
                }
            }
        }

        var high = (low + size - 1) & 0x7FFF_FFFF
        low  &= 0x7FFF_FFFF
        high = Math.max(low, high)
        var value: u32
        if not channel.errorLimit
        {
            value = low + .bits.getBelow(high - low)
        }
        else
        {
            // Bits halve the range until the error is small enough.
            value = (high + low + 1) >> 1
            while high - low > channel.errorLimit
            {
                if .bits.get(1)
                {
                    low = value
                }
                else
                {
                    high = value - 1
                }

                value = (high + low + 1) >> 1
            }
        }

        let isNegative = .bits.get(1) != 0
        if (.flags & FlagHybridBitrate) != 0
        {
            channel.decaySlowLevel()
            channel.slowLevel += logUnsigned(value)
        }

        return cast #bit(s32, isNegative ? ~value : value)
    }
}
