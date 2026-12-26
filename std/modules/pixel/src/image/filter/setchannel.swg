#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Bit mask selecting destination channels for [[Pixel.Image.setChannel]].
    #[Swag.EnumFlags]
    enum ChannelMode
    {
        Red                           // Red channel.
        Green                         // Green channel.
        Blue                          // Blue channel.
        Alpha                         // Alpha channel.
        RGB  = Red | Green | Blue     // All color channels.
        RGBA = RGB | Alpha            // All color and alpha channels.
    }

    // Selects the value copied into channels by [[Pixel.Image.setChannel]].
    enum ChannelValueMode
    {
        Color       // Use the explicit `color` byte.
        MinRGB      // Use the smallest color channel of the current pixel.
        MaxRGB      // Use the largest color channel of the current pixel.
        MeanRGB     // Use the arithmetic mean of the current color channels.
        Alpha       // Use the current alpha channel.
    }

    // Sets the alpha channel of every pixel to `value`.
    //
    // A format without alpha is left unchanged.
    mtd setAlpha(value: u8 = 0)
        where lends me
    {
        if not .pixelFormat.hasAlpha() or not .pixelFormat.isPacked()
        {
            return
        }

        if .pixelFormat != .BGRA8 or .alphaMode == .Premultiplied
        {
            var alpha = value / 255.0
            .transformLogicalPixels(ref alpha)
            {
                value.a = deref cast(*const f32, unwrap userData)
            }

            return
        }

        var alphaByte = value
        .visitVectorBytes(ref alphaByte) #code(block, data)
        {
            let alphaValue = cast(*u8, unwrap data)
            let alphaWord  = cast(u32, deref alphaValue) << 24
            let pixels     = Slice.loadAt!{Math.Simd.U32x4}(block, 0)
            Slice.storeAt(block, 0, (pixels & Math.Simd.splat(0x00FF_FFFF_u32)) | Math.Simd.splat(alphaWord))
        }

        let alphaWord = cast(u32, value) << 24
        let pixels    = .pixels.toSlice()
        let count     = .byteCount & ~3_u64
        var offset    = .byteCount & ~15_u64
        while offset < count
        {
            Slice.storeAt(pixels, offset, (Slice.loadAt!{u32}(pixels, offset) & 0x00FF_FFFF) | alphaWord)
            offset += 4
        }
    }

    // Writes one value into the selected channels of every pixel.
    //
    // `value` selects what is written, and `color` is the byte used by
    // [[Pixel.Image.ChannelValueMode.Color]]. Alpha is skipped for a format without alpha.
    mtd setChannel(mode: ChannelMode, value: ChannelValueMode, color: u8 = 0)
        where lends me
    {
        if not .pixelFormat.isPacked()
        {
            return
        }

        let hasStraightBgrStorage = (.pixelFormat == .BGR8 or .pixelFormat == .BGRA8) and .alphaMode == .Straight
        if not hasStraightBgrStorage
        {
            var selectedChannels = mode
            if not .pixelFormat.hasAlpha()
            {
                selectedChannels &= ~.Alpha
                if selectedChannels == 0 or value == .Alpha
                {
                    return
                }
            }

            var context = {mode: selectedChannels, valueMode: value, color: color / 255.0}
            .transformPixels(ref context)
            {
                let params  = deref cast(*const #decltype(context), unwrap userData)
                var logical = readLogicalPixelValue(pix, layout.pixelFormat, layout.alphaMode)
                var channelValue: f32
                switch #complete params.valueMode
                {
                case .Color:   channelValue = params.color
                case .MinRGB:  channelValue = Math.min(logical.r, logical.g, logical.b)
                case .MaxRGB:  channelValue = Math.max(logical.r, logical.g, logical.b)
                case .MeanRGB: channelValue = (logical.r + logical.g + logical.b) / 3
                case .Alpha:   channelValue = logical.a
                }

                if params.mode & .Red
                {
                    logical.r = channelValue
                }

                if params.mode & .Green
                {
                    logical.g = channelValue
                }

                if params.mode & .Blue
                {
                    logical.b = channelValue
                }

                if params.mode & .Alpha
                {
                    logical.a = channelValue
                }

                writeLogicalPixelValue(pix, layout.pixelFormat, layout.alphaMode, logical)
            }

            return
        }

        // A three-channel pixel has no alpha byte to read or write.
        var selectedChannels = mode
        if .pixelFormat == .BGR8
        {
            selectedChannels &= ~.Alpha
            if selectedChannels == 0 or value == .Alpha
            {
                return
            }
        }

        if value == .Color and .bytesPerPixel == 4
        {
            var mask = 0_u32
            if selectedChannels & .Blue
            {
                mask |= 0x0000_00FF
            }

            if selectedChannels & .Green
            {
                mask |= 0x0000_FF00
            }

            if selectedChannels & .Red
            {
                mask |= 0x00FF_0000
            }

            if selectedChannels & .Alpha
            {
                mask |= 0xFF00_0000
            }

            var context = {mask: mask, color: color}
            .visitVectorBytes(ref context) #code(block, data)
            {
                let params      = cast(*#decltype(context), unwrap data)
                let channelMask = Math.Simd.splat(params.mask)
                let replacement = cast #bit(Math.Simd.U32x4, Math.Simd.splat(params.color))
                let pixels      = Slice.loadAt!{Math.Simd.U32x4}(block, 0)
                Slice.storeAt(block, 0, (pixels & ~channelMask) | (replacement & channelMask))
            }

            let pixels = .pixels.toSlice()
            let count  = .byteCount & ~3_u64
            let word   = cast(u32, color) * 0x0101_0101
            var offset = .byteCount & ~15_u64
            while offset < count
            {
                Slice.storeAt(pixels, offset, (Slice.loadAt!{u32}(pixels, offset) & ~mask) | (word & mask))
                offset += 4
            }

            return
        }

        let image = .geometry()
        let rows  = .storedRows()
        parallel for |const image, rows, selectedChannels, value, color| row in rows.count()
        {
            // Local values: a write of a byte could change what a closure captured.
            let mode   = selectedChannels
            let source = value
            let fixed  = color
            let size   = cast(u64, image.bytesPerPixel)
            let bytes  = rows[row]
            for column in cast(u64, image.width)
            {
                let pix = bytes[column * size to][until size]
                var channelValue: u8
                switch #complete source
                {
                case .Color:   channelValue = fixed
                case .MinRGB:  channelValue = Math.min(pix[0], pix[1], pix[2])
                case .MaxRGB:  channelValue = Math.max(pix[0], pix[1], pix[2])
                case .MeanRGB: channelValue = cast(u8, ((pix[0] + #prom pix[1] + #prom pix[2]) / 3))
                case .Alpha:   channelValue = pix[3]
                }

                if mode & .Blue
                {
                    pix[0] = channelValue
                }

                if mode & .Green
                {
                    pix[1] = channelValue
                }

                if mode & .Red
                {
                    pix[2] = channelValue
                }

                if mode & .Alpha
                {
                    pix[3] = channelValue
                }
            }
        }
    }
}
