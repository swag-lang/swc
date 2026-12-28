#global #[Swag.StrictSafety]

using Core

internal func kernelFiltersAlpha(values: [..] const s32)->bool
{
    if values[1] <= 0
    {
        return false
    }

    for weight in values[2 to] where weight < 0
    {
        return false
    }
    return true
}

impl Image
{
    // Predefined convolution kernels for [[Pixel.Image.applyKernel]].
    //
    // Each value lists the kernel size, the normalization divisor (zero for none), then the
    // weights row by row, from the top row of the picture.
    #[Swag.Incomplete]
    public enum Kernel: [..] const s32
    {
        GaussianBlur3x3Light  = [3, 8, 0, 1, 0, 1, 4, 1, 0, 1, 0]      // Light 3-by-3 Gaussian blur.
        GaussianBlur3x3Strong = [3, 20, 1, 2, 1, 2, 8, 2, 1, 2, 1]     // Stronger 3-by-3 Gaussian blur.

        // Smooth 5-by-5 Gaussian blur.
        GaussianBlur5x5 = [5, 159,
                           2, 4, 5, 4, 2,
                           4, 9, 12, 9, 4,
                           5, 12, 15, 12, 5,
                           4, 9, 12, 9, 4,
                           2, 4, 5, 4, 2]

        BoxBlur3x3 = [3, 9, 1, 1, 1, 1, 1, 1, 1, 1, 1]     // Uniform 3-by-3 box blur.

        // Uniform 5-by-5 box blur.
        BoxBlur5x5 = [5, 25,
                      1, 1, 1, 1, 1,
                      1, 1, 1, 1, 1,
                      1, 1, 1, 1, 1,
                      1, 1, 1, 1, 1,
                      1, 1, 1, 1, 1]

        Sharpen3x3Strong = [3, 8, -1, -1, -1, -1, 16, -1, -1, -1, -1]     // Strong all-neighbor sharpening.
        Sharpen3x3Cross  = [3, 1, 0, -1, 0, -1, 5, -1, 0, -1, 0]          // Cross-shaped sharpening.
        Soften3x3        = [3, 20, 0, 1, 0, 1, 16, 1, 0, 1, 0]            // Mild cross-shaped softening.

        EmbossLeft3x3Light   = [3, 0, -1, -1, 0, -1, 3, 0, 0, 0, 0]      // Light emboss illuminated from the left.
        EmbossLeft3x3Medium  = [3, 0, -2, -2, 0, -2, 6, 0, 0, 0, 0]      // Medium emboss illuminated from the left.
        EmbossLeft3x3Strong  = [3, 0, -4, -4, 0, -4, 12, 0, 0, 0, 0]     // Strong emboss illuminated from the left.
        EmbossRight3x3Light  = [3, 0, 0, 0, 0, 0, -3, 1, 0, 1, 1]        // Light emboss illuminated from the right.
        EmbossRight3x3Medium = [3, 0, 0, 0, 0, 0, -6, 2, 0, 2, 2]        // Medium emboss illuminated from the right.
        EmbossRight3x3Strong = [3, 0, 0, 0, 0, 0, -12, 4, 0, 4, 4]       // Strong emboss illuminated from the right.

        Laplacian8           = [3, 0, -1, -1, -1, -1, 8, -1, -1, -1, -1]      // Eight-neighbor Laplacian edge detector.
        DiagonalGradient     = [3, 0, -5, 0, 0, 0, 0, 0, 0, 0, 5]             // Diagonal gradient edge detector.
        HorizontalGradient   = [3, 0, -1, -1, -1, 0, 0, 0, 1, 1, 1]           // Horizontal gradient edge detector.
        HorizontalLine       = [3, 0, -1, -1, -1, 2, 2, 2, -1, -1, -1]        // Horizontal line detector.
        Laplacian8Strong     = [3, 0, -5, -5, -5, -5, 40, -5, -5, -5, -5]     // Strong eight-neighbor Laplacian edge detector.
        Laplacian4           = [3, 0, 0, 1, 0, 1, -4, 1, 0, 1, 0]             // Four-neighbor Laplacian edge detector.
        SobelHorizontal3x3   = [3, 0, 1, 2, 1, 0, 0, 0, -1, -2, -1]           // Sobel horizontal-edge detector.
        SobelVertical3x3     = [3, 0, 1, 0, -1, 2, 0, -2, 1, 0, -1]           // Sobel vertical-edge detector.
        PrewittHorizontal3x3 = [3, 0, 1, 1, 1, 0, 0, 0, -1, -1, -1]           // Prewitt horizontal-edge detector.
        PrewittVertical3x3   = [3, 0, 1, 0, -1, 1, 0, -1, 1, 0, -1]           // Prewitt vertical-edge detector.
    }

    mtd doKernel(dstImage: *Image, kernel: Kernel)
        where lends me
        where lends dstImage
    {
        if not .pixelFormat.isPacked()
        {
            return
        }

        let kernelValues = cast([..] const s32, kernel)
        let filterAlpha  = .pixelFormat.hasAlpha() and kernelFiltersAlpha(kernelValues)

        if not .hasStraightByteColors() or filterAlpha
        {
            var context = {kernel: kernelValues, source: cast(*const Image, me), filterAlpha: filterAlpha}
            dstImage.transformPixels(ref context)
            {
                let params       = deref cast(*const #decltype(context), unwrap userData)
                let image        = params.source
                let radius       = params.kernel[0] / 2
                let coefficients = params.kernel[2 to]
                var next         = 0_u64
                var sum          = PixelValue{0, 0, 0, 0}
                var alphaSum: f32

                // The same pixel of the source.
                let size   = cast(u64, image.bytesPerPixel)
                let stride = cast(u64, image.rowStride)
                let own    = image.pixels.toSlice()[cast(u64, y) * stride + cast(u64, x) * size to][until size]

                // The buffer is bottom-up, so the top kernel row reads the highest buffer row.
                for var dy = -radius; dy <= radius; dy += 1
                {
                    let sourceY   = Math.clamp(y - dy, 0, image.height - 1)
                    let sourceRow = image.pixels.toSlice()[cast(u64, sourceY) * stride to][until stride]
                    for var dx = -radius; dx <= radius; dx += 1
                    {
                        let sourceX     = Math.clamp(x + dx, 0, image.width - 1)
                        let source      = sourceRow[cast(u64, sourceX) * size to][until size]
                        let sample      = readLogicalPixelValue(source, image.pixelFormat, image.alphaMode)
                        let coefficient = cast(f32, coefficients[next])
                        if params.filterAlpha
                        {
                            let weightedAlpha = sample.a * coefficient
                            sum.r    += sample.r * weightedAlpha
                            sum.g    += sample.g * weightedAlpha
                            sum.b    += sample.b * weightedAlpha
                            alphaSum += weightedAlpha
                        }
                        else
                        {
                            sum.r += sample.r * coefficient
                            sum.g += sample.g * coefficient
                            sum.b += sample.b * coefficient
                        }

                        next += 1
                    }
                }

                if params.filterAlpha
                {
                    if alphaSum > 0.0
                    {
                        sum.r /= alphaSum
                        sum.g /= alphaSum
                        sum.b /= alphaSum
                    }
                    else
                    {
                        let current = readLogicalPixelValue(own, image.pixelFormat, image.alphaMode)
                        sum.r = current.r
                        sum.g = current.g
                        sum.b = current.b
                    }
                }
                else
                {
                    let divisor = params.kernel[1]
                    if divisor > 1
                    {
                        let scale = cast(f32, divisor)
                        sum.r /= scale
                        sum.g /= scale
                        sum.b /= scale
                    }
                }

                sum.a = readLogicalPixelValue(own, image.pixelFormat, image.alphaMode).a
                writeLogicalPixelValue(pix, layout.pixelFormat, layout.alphaMode, sum)
            }

            return
        }

        var context = {kernel: cast([..] const s32, kernel), source: cast(*const Image, me)}
        dstImage.transformPixels(ref context)
        {
            let params        = cast(*const #decltype(context), unwrap userData)
            let image         = params.source
            let radius        = params.kernel[0] / 2
            let bytesPerPixel = image.bytesPerPixel
            let rowStride     = image.rowStride
            let width         = image.width
            let height        = image.height
            let pixels        = image.pixels.toSlice()
            let coefficients  = params.kernel[2 to]
            var next          = 0_u64

            var channel0Sum, channel1Sum, channel2Sum: s32

            // Interior pixels use contiguous rows without clamping each sample.
            if x >= radius and x <= width - radius - 1 and y >= radius and y <= height - radius - 1
            {
                let kernelWidth = cast(u64, radius) * 2 + 1
                let step        = cast(u64, bytesPerPixel)
                for row in kernelWidth
                {
                    // The rows go down in the picture, and back in the buffer.
                    let start  = (cast(u64, y + radius) - row) * cast(u64, rowStride) + cast(u64, x - radius) * step
                    let source = pixels[start to][until kernelWidth * step]
                    let line   = coefficients[row * kernelWidth to][until kernelWidth]
                    for coefficient, column in line
                    {
                        let sample = source[column * step to][until 3]
                        channel0Sum += cast(s32, sample[0]) * coefficient
                        channel1Sum += cast(s32, sample[1]) * coefficient
                        channel2Sum += cast(s32, sample[2]) * coefficient
                    }
                }
            }
            // Border pixels repeat the nearest edge sample.
            else
            {
                for var dy = -radius; dy <= radius; dy += 1
                {
                    let sourceY = Math.clamp(y - dy, 0, height - 1)
                    for var dx = -radius; dx <= radius; dx += 1
                    {
                        let sourceX     = Math.clamp(x + dx, 0, width - 1)
                        let source      = pixels[cast(u64, (sourceX * bytesPerPixel) + (sourceY * rowStride)) to][until 3]
                        let coefficient = coefficients[next]
                        channel0Sum += cast(s32, source[0]) * coefficient
                        channel1Sum += cast(s32, source[1]) * coefficient
                        channel2Sum += cast(s32, source[2]) * coefficient
                        next        += 1
                    }
                }
            }

            let divisor = params.kernel[1]
            if divisor > 1
            {
                channel0Sum, channel1Sum, channel2Sum /= divisor
            }

            pix[0] = cast(u8, Math.clamp(channel0Sum, 0, 255))
            pix[1] = cast(u8, Math.clamp(channel1Sum, 0, 255))
            pix[2] = cast(u8, Math.clamp(channel2Sum, 0, 255))
            if bytesPerPixel == 4
            {
                pix[3] = pixels[(x * bytesPerPixel) + (y * rowStride) + 3]
            }
        }
    }

    // Convolves the image with a predefined kernel, in place.
    //
    // Normalized kernels with non-negative weights filter visible colors using source alpha while
    // preserving each destination pixel's alpha. Kernels with negative weights preserve alpha and
    // filter color channels directly.
    public mtd applyKernel(kernel: Kernel)
        where ends .pixels
        where ends .workingBuffer
        where lends me
    {
        Swag.assert(.pixels.buffer != null)
        var result = .takeWorkingImage()
        .doKernel(ref result, kernel)
        .applyWorkingImage(ref result)
    }

    // Returns a copy of the image convolved with a predefined kernel.
    //
    // Normalized kernels with non-negative weights filter visible colors using source alpha while
    // preserving each destination pixel's alpha. Kernels with negative weights preserve alpha and
    // filter color channels directly.
    public mtd withKernelApplied(kernel: Kernel)->Image
        where lends me
    {
        Swag.assert(.pixels.buffer != null)
        var result: #returntype = .createSimilar(.width, .height)
        .doKernel(ref result, kernel)
        result.metadata = .metadata
        return result
    }
}
