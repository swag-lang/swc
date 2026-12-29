#global #[Swag.StrictSafety]
#global private

using Swag, Core

// Builds an image with uniform areas, gradients, and noise. Odd dimensions clip the last units.
func mixedImage(format: PixelFormat, width, height: s32)->Image
{
    var image = Image.create(width, height, format)
    let bytes = cast(u64, image.pixels.count) / (cast(u64, width) * cast(u64, height))
    var state = 19_u32
    for i in image.pixels.count
    {
        let x = i / bytes % cast(u64, width)
        let y = i / bytes / cast(u64, width)
        state = state * #wrap 1_664_525_u32 + #wrap 1_013_904_223_u32
        let area  = (x / 90 + y / 70) % 3
        let noise = area == 2 ? cast(u64, state >> 25) : 0_u64
        image.pixels[i] = cast(u8, (area ? x + y * 2 + i % bytes * 30 + noise : 90 + i % bytes) & 255)
    }

    return image
}

// Several workers write the same scan as one, for every arrangement of the components.
#test
{
    let workers = Swag.workerCount()
    defer Swag.setWorkerCount(workers)

    for format in [PixelFormat.Gray8, .BGR8, .RGBA8]
    {
        // The first size stays below the parallel threshold.
        for size in [[401, 397], [523, 509], [1033, 777], [4099, 71]]
        {
            let image = mixedImage(format, size[0], size[1])
            for chroma in [Jpg.EncodeChromaMode.Yuv444, .Yuv422, .Yuv420]
            {
                let options = Jpg.EncodeOptions{quality: 93, chroma: chroma}
                Swag.setWorkerCount(1)
                let serial = expect image.encodeToBytes("scan.jpg", options)
                for count in [3_u32, 4]
                {
                    Swag.setWorkerCount(count)
                    let joined = expect image.encodeToBytes("scan.jpg", options)
                    Swag.require(Slice.equals(serial.toSlice(), joined.toSlice()))
                }
            }
        }
    }
}

// Every partial block of a small gray image repeats its last row and column.
#test
{
    for height in 1 to 9
    {
        for width in 1 to 17
        {
            var image = Image.create(width, height, .Gray8)
            for i in image.pixels.count
            {
                image.pixels[i] = cast(u8, 60 + i % cast(u64, width) * 5 + i / cast(u64, width) * 7)
            }

            // The padded image has the same blocks.
            let fullWidth  = (width + 7) / 8 * 8
            let fullHeight = (height + 7) / 8 * 8
            var padded     = Image.create(fullWidth, fullHeight, .Gray8)
            for y in fullHeight
            {
                for x in fullWidth
                {
                    let source = Math.max(y - (fullHeight - height), 0) * width + Math.min(x, width - 1)
                    padded.pixels[y * fullWidth + x] = image.pixels[source]
                }
            }

            let options = Jpg.EncodeOptions{quality: 100}
            let first   = expect image.encodeToBytes("gray.jpg", options)
            let second  = expect padded.encodeToBytes("gray.jpg", options)
            let decoded = expect Image.decode("gray.jpg", first.toSlice())
            Swag.require(decoded.width == width and decoded.height == height)
            Swag.require(first.count == second.count)

            // The frame header stores the dimensions; everything else must match.
            var differences: u32
            for i in first.count where first[i] != second[i]
            {
                differences += 1
            }

            Swag.require(differences <= 2)
        }
    }
}
