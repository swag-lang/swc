#global #[Swag.StrictSafety]

//! Format: Graphics Interchange Format (GIF87a/GIF89a) decoder component.
//! Supported: Global/local palettes, transparency, interlacing, disposal, timing, loops, and sequential animation frames.
//! Not supported: Unknown extension labels and malformed or truncated sub-block streams.
//! Role: This file owns bounded byte reads and GIF extension parsing.
//
// @LICENCE: LicenseRef-Public-Domain
// @ORIGIN: gifdec, https://github.com/lecram/gifdec
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#gifdec

#global #[Swag.StrictSafety]
#global namespace Gif

using Swag, Core, Core.Errors

impl Parser
{
    mtd seek(len: u64) fail
    {
        discard try .takeBytes(len)
    }

    #[Swag.Inline]
    mtd readU8()->u8 fail
    {
        return (try .takeBytes(1))[0]
    }

    mtd readU16()->u16 fail
    {
        return Math.readLittleEndian!{u16}(try .takeBytes(2), 0)
    }

    mtd discardSubBlocks() fail
    {
        for
        {
            let size = try .readU8()
            if not size
            {
                break
            }

            try .seek(cast(u64, size))
        }
    }

    #[Swag.Propagate]
    mtd readPlainTextExt() fail
    {
        // Discard plain text metadata.
        .seek(13)

        // Discard plain text sub-blocks.
        .discardSubBlocks()

        // A graphic control extension applies to this plain-text rendering block, so it must
        // not carry over to the next image descriptor.
        .gce = {}
    }

    #[Swag.Propagate]
    mtd readGraphicControlExt() fail
    {
        if .readU8() != 4
        {
            fail InvalidFormatError{"GIF graphic control extension needs a four-byte payload"}
        }

        let rdit     = .readU8()
        let disposal = (rdit >> 2) & 7
        if disposal > 3
        {
            fail InvalidFormatError{"GIF graphic control extension has a reserved disposal method"}
        }

        .gce.disposal     = disposal
        .gce.input        = rdit & 2
        .gce.transparency = rdit & 1
        .gce.delay        = .readU16()
        .gce.tindex       = .readU8()

        if .readU8() != 0
        {
            fail InvalidFormatError{"GIF graphic control extension needs a zero terminator"}
        }
    }

    mtd readCommentExt() fail
    {
        try .discardSubBlocks()
    }

    #[Swag.Propagate]
    mtd readApplicationExt() fail
    {
        // Discard block size (always 0x0B)
        .seek(1)

        // Application Identifier
        let appId = .takeBytes(8)

        // Application Authentication Code
        .seek(3)

        if Slice.equals(appId, "NETSCAPE")
        {
            // Discard block size (0x03) and constant byte (0x01).
            .seek(2)
            .loopCount        = .readU16()
            .hasLoopExtension = true

            // Skip block terminator.
            .seek(1)
        }
        else
        {
            .discardSubBlocks()
        }
    }

    #[Swag.Propagate]
    mtd readExt() fail
    {
        let label = .readU8()
        switch label
        {
        case 0x01: .readPlainTextExt()
        case 0xF9: .readGraphicControlExt()
        case 0xFE: .readCommentExt()
        case 0xFF: .readApplicationExt()
        default:   fail UnsupportedFormatError{Errors.mkString(Format.toString("unknown extension: %", label))}
        }
    }
}
