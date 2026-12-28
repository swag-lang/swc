#global #[Swag.StrictSafety]
#global namespace ImageStatistics

using Core, Core.Math

#[Swag.Inline]
internal func haarPair(first, second: f32, detail: bool)->f32
{
    return (detail ? first - second : first + second) * 0.70710678118
}

#[Swag.Inline]
internal func haarSampleAxis(at, extent: s32, scale: f32)->struct { first, second: s32, fraction: f32 }
{
    let sample = Math.clamp((cast(f32, at) + 0.5) * scale - 0.5, 0, cast(f32, extent - 1))
    let first = cast(s32, sample)
    return {first, Math.min(first + 1, extent - 1), sample - cast(f32, first)}
}

#[Swag.Inline]
internal func haarBilinear(gray00, gray10, gray01, gray11, fx, fy: f32)->f32
{
    return gray00 * (1.0 - fx) * (1.0 - fy) + gray10 * fx * (1.0 - fy) +
           gray01 * (1.0 - fx) * fy + gray11 * fx * fy
}

internal func haarThumbnailSize(width, height: s32, windowSize: u32)->u32
{
    return Math.min(Math.roundUpToPowerOf2(cast(u32, Math.min(width, height))), windowSize)
}

func haarTransform2D(data: [..] const f32, size: u32, output: [..] f32)
{
    Slice.copy(output, data)
    var scratch: Array!{f32}
    scratch.resize(size)
    let temp = scratch.toSlice()

    // Decompose by levels
    var currentSize = size
    while currentSize > 1
    {
        for row in currentSize
        {
            haarTransform1D(output, row * size, currentSize, temp)
        }

        for col in currentSize
        {
            haarTransform1DVertical(output, col, currentSize, size, temp)
        }

        currentSize /= 2
    }
}

// 1D Haar transform on a row
func haarTransform1D(data: [..] f32, offset: s32, length: s32, temp: [..] f32)
{
    if length <= 1
    {
        return
    }

    let half = length / 2

    for i in half
    {
        temp[i] = haarPair(data[offset + i * 2], data[offset + i * 2 + 1], false)
    }
    for i in half
    {
        temp[half + i] = haarPair(data[offset + i * 2], data[offset + i * 2 + 1], true)
    }

    for i in length
    {
        data[offset + i] = temp[i]
    }
}

// 1D Haar transform on a column
func haarTransform1DVertical(data: [..] f32, col: s32, length: s32, stride: s32, temp: [..] f32)
{
    if length <= 1
    {
        return
    }

    let half = length / 2

    for i in half
    {
        temp[i] = haarPair(data[col + i * 2 * stride], data[col + (i * 2 + 1) * stride], false)
    }

    for i in half
    {
        temp[half + i] = haarPair(data[col + i * 2 * stride], data[col + (i * 2 + 1) * stride], true)
    }

    for i in length
    {
        data[col + i * stride] = temp[i]
    }
}

func resampleToGrayscale(image: Image, targetWidth, targetHeight: s32, output: [..] f32)
{
    Swag.assert(targetWidth > 0 and targetHeight > 0, "Target dimensions must be positive")
    let scaleX = cast(f32, image.width) / cast(f32, targetWidth)
    let scaleY = cast(f32, image.height) / cast(f32, targetHeight)

    for y in targetHeight
    {
        let row = haarSampleAxis(y, image.height, scaleY)
        for x in targetWidth
        {
            let column = haarSampleAxis(x, image.width, scaleX)
            let gray00 = image.pixelColor(column.first, row.first).grayscaleValue()
            let gray10 = image.pixelColor(column.second, row.first).grayscaleValue()
            let gray01 = image.pixelColor(column.first, row.second).grayscaleValue()
            let gray11 = image.pixelColor(column.second, row.second).grayscaleValue()
            output[y * targetWidth + x] = haarBilinear(gray00, gray10, gray01, gray11, column.fraction, row.fraction)
        }
    }
}

// Holds the multi-scale Haar wavelet coefficients of a grayscale image thumbnail.
public struct HaarFeatures
{
    public
    {
        coefficients: Array!{f32}     // Multi-scale Haar coefficients
        size:         s32             // Representation size (power of 2)
        levels:       s32             // Number of decomposition levels
    }
}

// Returns the Haar coefficients of a grayscale thumbnail of `image`.
//
// The thumbnail side is the smaller image dimension rounded up to a power of two, capped at
// `windowSize`, which must be a power of two of at least 32.
public func extractHaarFeatures(image: Image, windowSize: u32 = 128)->HaarFeatures
{
    Swag.assert(Math.isPowerOf2(windowSize))
    Swag.assert(windowSize >= 32)

    var features: #returntype

    // Determine optimal size
    let targetSize = haarThumbnailSize(image.width, image.height, windowSize)
    features.size   = cast(s32, targetSize)
    features.levels = cast(s32, Math.log2(cast(f32, targetSize)))     // Number of decomposition levels

    // Total coefficients = size * size (all levels included)
    features.coefficients.resize(targetSize * targetSize)

    // Convert image to grayscale and resize
    var grayImage: Array!{f32}
    grayImage.resize(targetSize * targetSize)
    image.resampleToGrayscale(cast(s32, targetSize), cast(s32, targetSize), grayImage.toSlice())

    // 2D Haar transform
    haarTransform2D(grayImage.toSlice(), targetSize, features.coefficients.toSlice())
    return features
}

// Returns the similarity of two feature sets, from 0 to 1.
//
// The DC term and every detail level contribute the absolute normalized correlation of their
// coefficients. Level `l` weighs `2^(levels - l)`: the DC term weighs most, then the detail
// levels from the finest to the coarsest. Both sets must have the same size.
public func compareHaarCoefficients(haar1, haar2: HaarFeatures)->f32
{
    Swag.assert(haar1.size == haar2.size, "Haar features must have same size")

    var totalSimilarity: f64 = 0.0
    var totalWeight:     f64 = 0.0
    let size = haar1.size

    // Level 0 is the DC term; levels 1 to 'levels' are the detail bands, the last one being the
    // three single coefficients next to the DC term.
    for level in 0 to haar1.levels
    {
        let weight = Math.pow(2.0, cast(f64, (haar1.levels - level)))

        var levelSimilarity: f64 = 0.0
        var levelNorm1:      f64 = 0.0
        var levelNorm2:      f64 = 0.0

        if level == 0
        {
            // DC component
            let c1 = cast(f64, haar1.coefficients[0])
            let c2 = cast(f64, haar2.coefficients[0])
            levelSimilarity = c1 * c2
            levelNorm1      = c1 * c1
            levelNorm2      = c2 * c2
        }
        else
        {
            let levelSize = size >> level

            // LH (horizontal details): top-right
            for y in 0 until levelSize
            {
                for x in levelSize until levelSize * 2
                {
                    let idx = y * size + x
                    let c1  = cast(f64, haar1.coefficients[idx])
                    let c2  = cast(f64, haar2.coefficients[idx])
                    levelSimilarity += c1 * c2
                    levelNorm1      += c1 * c1
                    levelNorm2      += c2 * c2
                }
            }

            // HL (vertical details): bottom-left
            for y in levelSize until levelSize * 2
            {
                for x in 0 until levelSize
                {
                    let idx = y * size + x
                    let c1  = cast(f64, haar1.coefficients[idx])
                    let c2  = cast(f64, haar2.coefficients[idx])
                    levelSimilarity += c1 * c2
                    levelNorm1      += c1 * c1
                    levelNorm2      += c2 * c2
                }
            }

            // HH (diagonal details): bottom-right
            for y in levelSize until levelSize * 2
            {
                for x in levelSize until levelSize * 2
                {
                    let idx = y * size + x
                    let c1  = cast(f64, haar1.coefficients[idx])
                    let c2  = cast(f64, haar2.coefficients[idx])
                    levelSimilarity += c1 * c2
                    levelNorm1      += c1 * c1
                    levelNorm2      += c2 * c2
                }
            }
        }

        let denominator = Math.sqrt(levelNorm1 * levelNorm2)
        if denominator > 0.0
        {
            levelSimilarity = Math.abs(levelSimilarity / denominator)
        }
        else
        {
            levelSimilarity = (levelNorm1 == 0.0 and levelNorm2 == 0.0) ? 1.0 : 0.0
        }

        totalSimilarity += levelSimilarity * weight
        totalWeight     += weight
    }

    if totalWeight > 0.0
    {
        return cast(f32, (totalSimilarity / totalWeight))
    }

    return 0.0_f32     // Considered more neutral than 1.0
}

// Returns the Haar similarity of two images, from 0 to 1.
//
// See [[Pixel.ImageStatistics.extractHaarFeatures]] for `windowSize`.
public func haarCompareTo(one, two: Image, windowSize: u32 = 128)->f32
{
    Swag.assert(Math.isPowerOf2(windowSize))
    Swag.assert(windowSize >= 32)

    let haar1 = one.extractHaarFeatures(windowSize)
    let haar2 = two.extractHaarFeatures(windowSize)
    return compareHaarCoefficients(haar1, haar2)
}

// Returns the Haar coefficients of a `windowSize` grayscale thumbnail sampled by nearest neighbor.
//
// This is faster and coarser than [[Pixel.ImageStatistics.extractHaarFeatures]].
public func quickExtractHaarFeatures(image: Image, windowSize: u32 = 32)->HaarFeatures
{
    Swag.assert(Math.isPowerOf2(windowSize))
    Swag.assert(windowSize >= 32)
    Swag.assert(image.width > 0 and image.height > 0, "Image must have positive dimensions")

    var features: #returntype
    features.coefficients.resize(windowSize * windowSize)
    features.size   = cast(s32, windowSize)
    features.levels = cast(s32, Math.log2(cast(f32, windowSize)))     // Number of decomposition levels

    // Fast grayscale resizing with proper bounds checking
    var grayData: Array!{f32}
    grayData.resize(windowSize * windowSize)
    let grayBuf = grayData.toSlice()

    let stepX = cast(f32, image.width) / cast(f32, windowSize)
    let stepY = cast(f32, image.height) / cast(f32, windowSize)

    for y in windowSize
    {
        let srcY = Math.min(cast(s32, (cast(f32, y) * stepY)), image.height - 1)
        for x in windowSize
        {
            let srcX  = Math.min(cast(s32, (cast(f32, x) * stepX)), image.width - 1)
            let color = image.pixelColor(srcX, srcY)
            let gray  = color.grayscaleValue()
            grayBuf[y * windowSize + x] = gray
        }
    }

    // 2D Haar transform
    haarTransform2D(grayData.toSlice(), windowSize, features.coefficients.toSlice())
    return features
}

// Returns the absolute normalized correlation of all coefficients of two feature sets, from 0 to 1.
public func quickCompareHaarCoefficients(haar1, haar2: HaarFeatures)->f32
{
    Swag.assert(haar1.size == haar2.size, "Haar features must have same size")

    var norm1, norm2, correlation: f64
    let coeffCount = haar1.coefficients.count

    for i in coeffCount
    {
        let c1 = cast(f64, haar1.coefficients[i])
        let c2 = cast(f64, haar2.coefficients[i])
        correlation += c1 * c2
        norm1       += c1 * c1
        norm2       += c2 * c2
    }

    let denominator = Math.sqrt(norm1 * norm2)
    if denominator > 0.0
    {
        return cast(f32, Math.abs(correlation / denominator))
    }

    return (norm1 == 0.0 and norm2 == 0.0) ? 1.0_f32 : 0.0_f32
}

// Returns the quick Haar similarity of two images, from 0 to 1.
public func quickHaarCompareTo(one, two: Image, windowSize: u32 = 32)->f32
{
    Swag.assert(Math.isPowerOf2(windowSize))
    Swag.assert(windowSize >= 32)

    let haar1 = one.quickExtractHaarFeatures(windowSize)
    let haar2 = two.quickExtractHaarFeatures(windowSize)
    return quickCompareHaarCoefficients(haar1, haar2)
}
