//! JPEG 2000 MQ arithmetic decoding and bypass bit input.
#global namespace Jp2Tier1

using Swag, Core

private struct Probability
{
    qe:       u16
    nextMps:  u8
    nextLps:  u8
    exchange: bool
}

// ITU-T T.800 Annex C probability estimation table.
private const Probabilities: [47] Probability =
    [
        {0x5601, 1, 1, true}, {0x3401, 2, 6, false},
        {0x1801, 3, 9, false}, {0x0AC1, 4, 12, false},
        {0x0521, 5, 29, false}, {0x0221, 38, 33, false},
        {0x5601, 7, 6, true}, {0x5401, 8, 14, false},
        {0x4801, 9, 14, false}, {0x3801, 10, 14, false},
        {0x3001, 11, 17, false}, {0x2401, 12, 18, false},
        {0x1C01, 13, 20, false}, {0x1601, 29, 21, false},
        {0x5601, 15, 14, true}, {0x5401, 16, 14, false},
        {0x5101, 17, 15, false}, {0x4801, 18, 16, false},
        {0x3801, 19, 17, false}, {0x3401, 20, 18, false},
        {0x3001, 21, 19, false}, {0x2801, 22, 19, false},
        {0x2401, 23, 20, false}, {0x2201, 24, 21, false},
        {0x1C01, 25, 22, false}, {0x1801, 26, 23, false},
        {0x1601, 27, 24, false}, {0x1401, 28, 25, false},
        {0x1201, 29, 26, false}, {0x1101, 30, 27, false},
        {0x0AC1, 31, 28, false}, {0x09C1, 32, 29, false},
        {0x08A1, 33, 30, false}, {0x0521, 34, 31, false},
        {0x0441, 35, 32, false}, {0x02A1, 36, 33, false},
        {0x0221, 37, 34, false}, {0x0141, 38, 35, false},
        {0x0111, 39, 36, false}, {0x0085, 40, 37, false},
        {0x0049, 41, 38, false}, {0x0025, 42, 39, false},
        {0x0015, 43, 40, false}, {0x0009, 44, 41, false},
        {0x0005, 45, 42, false}, {0x0001, 45, 43, false},
        {0x5601, 46, 46, false}]

// A word holds Qe and both complete successor context states for the current MPS.
private func buildTransitions()->[94] u32
{
    var result: #returntype
    for probability, index in Probabilities
    {
        for mpsBit in 2_u32
        {
            let nextMps = (cast(u32, probability.nextMps) << 1) | mpsBit
            let nextLps = (cast(u32, probability.nextLps) << 1) | (probability.exchange ? mpsBit ^ 1 : mpsBit)
            result[index * 2 + mpsBit] = probability.qe | (nextMps << 16) | (nextLps << 24)
        }
    }

    return result
}

private const Transitions = #run buildTransitions()

internal const InitialMqContexts: [19] u8 = [8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 92]

#[Swag.Inline]
internal func mqTransition(encoded: u8)->u32 => Transitions[encoded]


internal struct Coder
{
    contexts:         [19] u8
    bytes:            const [..] u8
    offset:           u64
    code, interval:   u32
    bits:             u32
    currentByte:      u32
    unexpectedMarker: bool
}

internal impl Coder
{
    mtd resetContexts()
    {
        .contexts = InitialMqContexts
    }

    #[Swag.Inline]
    private mtd const peek(offset: u64)->u32
    {
        // Segment decoding uses a virtual marker after the last stored byte.
        return offset < .bytes.count ? cast(u32, .bytes[offset]) : 255_u32
    }

    #[Swag.Inline]
    private mtd nextByte()
    {
        let current = .currentByte
        let next    = .peek(.offset + 1)
        if current == 255
        {
            if next > 0x8F
            {
                .unexpectedMarker = .unexpectedMarker or .offset + 1 < .bytes.count
                .code += #wrap 0xFF00
                .bits = 8
            }
            else
            {
                .offset      += 1
                .currentByte = next
                .code        += #wrap (next << 9)
                .bits        = 7
            }
        }
        else
        {
            .offset      += 1
            .currentByte = next
            .code        += #wrap (next << 8)
            .bits        = 8
        }
    }

    mtd start(bytes: const [..] u8, raw: bool)
    {
        .bytes            = bytes
        .offset           = 0
        .bits             = 0
        .currentByte      = 0
        .unexpectedMarker = false
        if not raw
        {
            .interval    = 0x8000
            .currentByte = .peek(0)
            .code        = .currentByte << 16
            .nextByte()
            .code <<= 7
            .bits -= 7
        }
    }

    #[Swag.Inline]
    private mtd renormalize()
    {
        while .interval < 0x8000
        {
            if not .bits
            {
                .nextByte()
            }

            .interval <<= 1
            .code     <<= 1
            .bits     -= 1
        }
    }

    #[Swag.Inline]
    mtd read(context: u32)->u32
    {
        let slot       = .contexts.buffer + context
        let encoded    = slot[0]
        let transition = Transitions[encoded]
        let qe         = transition & 0xFFFF
        let mps        = cast(u32, encoded & 1)
        .interval -= qe
        let lowerCode = (.code >> 16) < qe
        if not lowerCode
        {
            .code -= qe << 16
            if .interval >= 0x8000
            {
                return mps
            }
        }

        let lps = lowerCode != (.interval < qe)
        if lowerCode
        {
            .interval = qe
        }

        slot[0] = cast(u8, (lps ? transition >> 24 : (transition >> 16) & 255))

        .renormalize()
        return lps ? mps ^ 1 : mps
    }

    #[Swag.Inline]
    mtd readRaw()->u32
    {
        if not .bits
        {
            let next = .peek(.offset)
            if .currentByte == 255 and next > 0x8F
            {
                .unexpectedMarker = .unexpectedMarker or .offset < .bytes.count
                .bits = 8
            }
            else
            {
                .bits        = .currentByte == 255 ? 7 : 8
                .currentByte = next
                .offset      += 1
            }
        }

        .bits -= 1
        return (.currentByte >> .bits) & 1
    }
}
