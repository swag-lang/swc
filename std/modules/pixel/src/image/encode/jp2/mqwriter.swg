//! Role: Encodes JPEG 2000 code block decisions with the Annex C MQ coder.

#global namespace Jp2Tier1
#global #[Swag.StrictSafety]
#global private

using Swag, Core

internal struct MqEncoder
{
    contexts: [19] u8 = InitialMqContexts
    bytes:    Array!{u8}
    interval, code, available: u32
}

internal impl MqEncoder
{
    mtd resetContexts()
    {
        .contexts = InitialMqContexts
    }

    mtd start()
        where ends .bytes
    {
        .bytes.clear()

        // The first BYTEOUT may carry into this byte. It is not part of the segment.
        .bytes.add(0_u8)
        .interval  = 0x8000
        .code      = 0
        .available = 12
    }

    #[Swag.Inline]
    private mtd byteOut()
    {
        let previous = .bytes.count - 1
        if .bytes[previous] != 255 and (.code & 0x0800_0000)
        {
            .bytes[previous] += 1
            .code &= 0x07FF_FFFF
        }

        if .bytes[previous] == 255
        {
            .bytes.add(cast(u8, .code >> 20))
            .code      &= 0x000F_FFFF
            .available = 7
        }
        else
        {
            .bytes.add(cast(u8, .code >> 19))
            .code      &= 0x0007_FFFF
            .available = 8
        }
    }

    #[Swag.Inline]
    private mtd renormalize()
    {
        while .interval < 0x8000
        {
            .interval  <<= 1
            .code      <<= 1
            .available -= 1
            if not .available
            {
                .byteOut()
            }
        }
    }

    #[Swag.Inline]
    mtd write(context, bit: u32)
        where ends .bytes
    {
        let encoded = .contexts[context]
        let next    = mqTransition(encoded)
        let qe      = next & 0xFFFF
        .interval -= qe
        if bit == (encoded & 1)
        {
            if .interval >= 0x8000
            {
                .code += qe
                return
            }

            if .interval < qe
            {
                .interval = qe
            }
            else
            {
                .code += qe
            }

            .contexts[context] = cast(u8, (next >> 16) & 255)
        }
        else
        {
            if .interval < qe
            {
                .code += qe
            }
            else
            {
                .interval = qe
            }

            .contexts[context] = cast(u8, next >> 24)
        }

        .renormalize()
    }

    mtd finish()->Array!{u8}
        where ends .bytes
    {
        let upper = .code + .interval
        .code |= 0xFFFF
        if .code >= upper
        {
            .code -= 0x8000
        }

        .code <<= .available
        .byteOut()
        .code <<= .available
        .byteOut()
        if .bytes[.bytes.count - 1] == 255
        {
            .bytes.removeBack()
        }

        .bytes.removeAtOrdered(0)
        return #move .bytes
    }
}
