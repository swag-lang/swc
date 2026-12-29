#global #[Swag.StrictSafety]
//! JPEG 2000 code block contexts and bypass bit input.
#global namespace Jp2Tier1

using Swag, Core

internal const InitialMqContexts: [19] u8 = [8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 92]

#[Swag.Inline]
internal func mqTransition(encoded: u8)->u32 => Mq.transition(encoded)

internal struct Coder
{
    contexts:       [19] Mq.Context
    decoder:        Mq.Decoder
    bytes:          [..] const u8
    offset:         u64
    bits:           u32
    currentByte:    u32
    raw, rawMarker: bool
}

internal impl Coder
{
    mtd resetContexts()
    {
        #assert(#sizeof(Mq.Context) == #sizeof(u8))
        Slice.copy(Slice.asMutableBytes(.contexts), InitialMqContexts)
    }

    mtd start(bytes: [..] const u8, raw: bool)
        where .bytes keeps bytes
        where .decoder.bytes keeps bytes
    {
        .raw = raw
        if raw
        {
            .bytes       = bytes
            .offset      = 0
            .bits        = 0
            .currentByte = 0
            .rawMarker   = false
        }
        else
        {
            .decoder.start(bytes)
        }
    }

    mtd const unexpectedMarker()->bool => .raw ? .rawMarker : .decoder.hasUnexpectedMarker()

    #[Swag.Inline]
    private mtd const peek(offset: u64)->u32 => offset < .bytes.count ? cast(u32, .bytes[offset]) : 255_u32

    #[Swag.Inline]
    mtd read(context: u32)->u32 => .decoder.read(ref .contexts[context])

    #[Swag.Inline]
    mtd readRaw()->u32
    {
        if not .bits
        {
            let next = .peek(.offset)
            if .currentByte == 255 and next > 0x8F
            {
                .rawMarker = .rawMarker or .offset < .bytes.count
                .bits      = 8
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
