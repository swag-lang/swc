//! Format: JPEG 2000 Part 1 codestreams in a HEIF item.
//
#global #[Swag.StrictSafety]
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

impl Container
{
    mtd const decodeJpeg2000(item: *const Item, layout: *const Layout, options: DecodeOptions, hasContainerProfile: bool, preferredSide = 0_u32)->Image fail
    {
        if layout.jpeg2000Header == null
        {
            fail InvalidFormatError{"HEIF JPEG 2000 item has no configuration"}
        }

        let coefficients = layout.colorCoefficients
        let sycc         = layout.hasColor and coefficients != 0 and coefficients != 2
        if sycc and (not layout.fullRange or (coefficients != 5 and coefficients != 6))
        {
            fail UnsupportedFormatError{"HEIF JPEG 2000 requires RGB, grayscale, or full-range BT.601 color"}
        }

        var storage: Array!{u8}
        let bytes = try .itemBytes(item, ref storage)
        var embeddedOptions = options
        embeddedOptions.decodeMetadata = options.decodeMetadata and not hasContainerProfile
        return try Jp2.decodeCodestream(bytes,
                                        layout.jpeg2000Header,
                                        cast(u32, layout.width),
                                        cast(u32, layout.height),
                                        embeddedOptions,
                                        sycc,
                                        preferredSide)
    }

    mtd const decodeReducedPreview(preferredSide: u32, options: DecodeOptions)->Image fail
        where waits
    {
        try checkDecodeCancellation()
        let resolved = try .resolveImage(.primary)
        let source   = ref resolved.sourceLayout
        if resolved.source.kind != Jpeg2000Id or resolved.alpha.item or source.aperture.width
        {
            fail UnsupportedFormatError{"HEIF reduced previews require a JPEG 2000 primary without apertures or external alpha"}
        }

        var transform = Layout{rotation: source.rotation, mirrored: source.mirrored}
        for ref step in resolved.transforms
        {
            if step.aperture.width
            {
                fail UnsupportedFormatError{"HEIF reduced previews require whole-image transformations"}
            }

            transform.addRotation((4 - step.rotation) & 3)
            if step.mirrored
            {
                transform.addMirror(1)
            }
        }

        let signal = try .colorSignal(ref resolved)
        if signal.isHighRange()
        {
            fail UnsupportedFormatError{"HEIF reduced previews do not convert HDR transfer functions"}
        }

        let layout = resolved.outputLayout()
        var image  = #move try .decodeJpeg2000(resolved.source, source, options, layout.icc.count != 0, preferredSide)
        let turns  = transform.orientation() >= 5
        if turns
        {
            try checkGeometry(image.height, image.width, options, image.pixelFormat)
        }

        if options.decodePixels
        {
            transform.transform(ref image)
        }
        else if turns
        {
            var described = Image.describe(image.height, image.width, image.pixelFormat, image.alphaMode)
            described.metadata = #move image.metadata
            image = #move described
        }

        if options.decodeMetadata
        {
            .writeMetadata(.primary, layout, signal, ref image)
        }

        return #move image
    }
}
