//! Format: JPEG 2000 Part 1 codestreams in a HEIF item.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

impl Container
{
    mtd const decodeJpeg2000(item: const *Item, layout: const *Layout, options: DecodeOptions,
                            hasContainerProfile: bool)->Image fail
    {
        if layout.jpeg2000Header == null
        {
            fail InvalidFormatError{"HEIF JPEG 2000 item has no configuration"}
        }

        let coefficients = layout.colorCoefficients
        let sycc = layout.hasColor and coefficients != 0 and coefficients != 2
        if sycc and (not layout.fullRange or (coefficients != 5 and coefficients != 6))
        {
            fail UnsupportedFormatError{"HEIF JPEG 2000 requires RGB, grayscale, or full-range BT.601 color"}
        }

        var storage: Array!{u8}
        let bytes = try .itemBytes(item, &storage)
        var embeddedOptions = options
        embeddedOptions.decodeMetadata = options.decodeMetadata and not hasContainerProfile
        return try Jp2.decodeCodestream(bytes, layout.jpeg2000Header, cast(u32, layout.width), cast(u32, layout.height), embeddedOptions, sycc)
    }
}
