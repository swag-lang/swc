#global internal

using Core

const IntraTestStride = 32_u64

func referenceIntra4x4(mode: u32, dst: [*] u8, hasLeft, hasTop, hasCorner, hasTopRight: bool)
{
    var top:  [8] u8
    var left: [4] u8
    for index in 4_u64
    {
        top[index]  = hasTop ? (dst - IntraTestStride)[index] : 128
        left[index] = hasLeft ? (dst - 1)[index * IntraTestStride] : 128
    }

    for index in 4_u64 until 8
    {
        if hasTopRight
        {
            top[index] = (dst - IntraTestStride)[index]
        }
        else if hasTop
        {
            top[index] = top[3]
        }
        else
        {
            top[index] = 128
        }
    }

    switch mode
    {
    case H264.IntraVertical:
        for row in 4_u64
        {
            for column in 4_u64
            {
                dst[row * IntraTestStride + column] = top[column]
            }
        }

    case H264.IntraHorizontal:
        for row in 4_u64
        {
            for column in 4_u64
            {
                dst[row * IntraTestStride + column] = left[row]
            }
        }

    case H264.IntraDc:
        var sum   = 0_u32
        var count = 0_u32
        if hasTop
        {
            for index in 4_u64
            {
                sum += top[index]
            }

            count += 4
        }

        if hasLeft
        {
            for index in 4_u64
            {
                sum += left[index]
            }

            count += 4
        }

        let value = count == 8 ? cast(u8, ((sum + 4) >> 3)) : (count == 4 ? cast(u8, ((sum + 2) >> 2)) : 128)
        for row in 4_u64
        {
            for column in 4_u64
            {
                dst[row * IntraTestStride + column] = value
            }
        }

    case H264.IntraDownLeft:
        for row in 4_u64
        {
            for column in 4_u64
            {
                let diag  = row + column
                let value = diag == 6 ? (cast(s32, top[6]) + 3 * cast(s32, top[7]) + 2) >> 2 : (cast(s32, top[diag]) + 2 * cast(s32, top[1 + diag]) + cast(s32, top[2 + diag]) + 2) >> 2
                dst[row * IntraTestStride + column] = cast(u8, value)
            }
        }

    case H264.IntraDownRight, H264.IntraVerticalRight, H264.IntraHorizontalDown:
        let corner = hasCorner ? cast(s32, (dst - IntraTestStride - 1)[0]) : 128
        let above  = [cast(s32, left[0]), corner, cast(s32, top[0]), cast(s32, top[1]), cast(s32, top[2]), cast(s32, top[3])]
        let beside = [cast(s32, top[0]), corner, cast(s32, left[0]), cast(s32, left[1]), cast(s32, left[2]), cast(s32, left[3])]
        for row in 4_s32
        {
            for column in 4_s32
            {
                var value: s32
                if mode == H264.IntraDownRight
                {
                    let diagonal = column - row
                    if diagonal > 0
                    {
                        value = (above[diagonal] + 2 * above[diagonal + 1] + above[diagonal + 2] + 2) >> 2
                    }
                    else if diagonal < 0
                    {
                        value = (beside[-diagonal] + 2 * beside[1 - diagonal] + beside[2 - diagonal] + 2) >> 2
                    }
                    else
                    {
                        value = (beside[2] + 2 * corner + above[2] + 2) >> 2
                    }
                }
                else
                {
                    let vertical = mode == H264.IntraVerticalRight
                    let across   = vertical ? column : row
                    let down     = vertical ? row : column
                    let first    = vertical ? above.buffer : beside.buffer
                    let other    = vertical ? beside.buffer : above.buffer
                    let edge     = across - (down >> 1)
                    let position = 2 * across - down
                    if position >= 0 and position & 1 == 0
                    {
                        value = (first[edge + 1] + first[edge + 2] + 1) >> 1
                    }
                    else if position >= -1
                    {
                        value = (first[edge] + 2 * first[edge + 1] + first[edge + 2] + 2) >> 2
                    }
                    else
                    {
                        value = (other[-position + 1] + 2 * other[-position] + other[-position - 1] + 2) >> 2
                    }
                }

                dst[cast(u64, row) * IntraTestStride + cast(u64, column)] = cast(u8, value)
            }
        }

    case H264.IntraVerticalLeft:
        for row in 4_u64
        {
            for column in 4_u64
            {
                let k     = column + (row >> 1)
                let value = row & 1 == 0 ? (cast(s32, top[k]) + cast(s32, top[1 + k]) + 1) >> 1 : (cast(s32, top[k]) + 2 * cast(s32, top[1 + k]) + cast(s32, top[2 + k]) + 2) >> 2
                dst[row * IntraTestStride + column] = cast(u8, value)
            }
        }

    case H264.IntraHorizontalUp:
        for row in 4_u64
        {
            for column in 4_u64
            {
                let z = column + 2 * row
                var value: s32
                if z > 5
                {
                    value = left[3]
                }
                else if z == 5
                {
                    value = (cast(s32, left[2]) + 3 * cast(s32, left[3]) + 2) >> 2
                }
                else if z & 1 == 0
                {
                    value = (cast(s32, left[row + (column >> 1)]) + cast(s32, left[1 + row + (column >> 1)]) + 1) >> 1
                }
                else
                {
                    value = (cast(s32, left[row + (column >> 1)]) + 2 * cast(s32, left[1 + row + (column >> 1)]) + cast(s32, left[2 + row + (column >> 1)]) + 2) >> 2
                }

                dst[row * IntraTestStride + column] = cast(u8, value)
            }
        }

    default:
        Swag.require(false)
    }
}

func referenceIntra16x16(mode: u32, dst: [*] u8, hasLeft, hasTop: bool)
{
    switch mode
    {
    case H264.Intra16Vertical:
        for row in 16_u64
        {
            for column in 16_u64
            {
                dst[row * IntraTestStride + column] = (dst - IntraTestStride)[column]
            }
        }

    case H264.Intra16Horizontal:
        for row in 16_u64
        {
            for column in 16_u64
            {
                dst[row * IntraTestStride + column] = (dst - 1)[row * IntraTestStride]
            }
        }

    case H264.Intra16Dc:
        var sum   = 0_s32
        var count = 0_s32
        if hasLeft
        {
            for row in 16_u64
            {
                sum += cast(s32, (dst - 1)[row * IntraTestStride])
            }

            count += 16
        }

        if hasTop
        {
            for column in 16_u64
            {
                sum += cast(s32, (dst - IntraTestStride)[column])
            }

            count += 16
        }

        let value = count == 32 ? (sum + 16) >> 5 : (count == 16 ? (sum + 8) >> 4 : 128)
        for row in 16_u64
        {
            for column in 16_u64
            {
                dst[row * IntraTestStride + column] = cast(u8, value)
            }
        }

    case H264.Intra16Plane:
        var h = cast(s32, (dst - IntraTestStride)[8]) - cast(s32, (dst - IntraTestStride)[6])
        var v = cast(s32, (dst - 1)[8 * IntraTestStride]) - cast(s32, (dst - 1)[6 * IntraTestStride])
        for k in 2 to 8
        {
            let topRight = cast(s32, (dst - IntraTestStride)[cast(u64, (7 + k))])
            let topLeft  = k == 8 ? cast(s32, (dst - IntraTestStride - 1)[0]) : cast(s32, (dst - IntraTestStride)[cast(u64, (7 - k))])
            h += k * (topRight - topLeft)
            let leftDown = cast(s32, (dst - 1)[cast(u64, (7 + k)) * IntraTestStride])
            let leftUp   = k == 8 ? cast(s32, (dst - IntraTestStride - 1)[0]) : cast(s32, (dst - 1)[cast(u64, (7 - k)) * IntraTestStride])
            v += k * (leftDown - leftUp)
        }

        h = (5 * h + 32) >> 6
        v = (5 * v + 32) >> 6
        var a = 16 * (cast(s32, (dst - 1)[15 * IntraTestStride]) + cast(s32, (dst - IntraTestStride)[15]) + 1) - 7 * (v + h)
        for row in 16_u64
        {
            var b = a
            a += v
            for column in 16_u64
            {
                dst[row * IntraTestStride + column] = H264.clampPixel(b >> 5)
                b += h
            }
        }

    default:
        Swag.require(false)
    }
}

func referenceIntraChroma(mode: u32, dst: [*] u8, hasLeft, hasTop: bool)
{
    switch mode
    {
    case H264.IntraChromaDc:
        var sumTopLeft    = 0_s32
        var sumTopRight   = 0_s32
        var sumBottomLeft = 0_s32
        for index in 4_u64
        {
            if hasTop
            {
                sumTopLeft  += cast(s32, (dst - IntraTestStride)[index])
                sumTopRight += cast(s32, (dst - IntraTestStride)[4 + index])
            }

            if hasLeft
            {
                sumTopLeft    += cast(s32, (dst - 1)[index * IntraTestStride])
                sumBottomLeft += cast(s32, (dst - 1)[(4 + index) * IntraTestStride])
            }
        }

        var dc0, dc1, dc2, dc3: s32
        if hasTop and hasLeft
        {
            dc0 = (sumTopLeft + 4) >> 3
            dc1 = (sumTopRight + 2) >> 2
            dc2 = (sumBottomLeft + 2) >> 2
            dc3 = (sumTopRight + sumBottomLeft + 4) >> 3
        }
        else if hasTop
        {
            dc0 = (sumTopLeft + 2) >> 2
            dc1 = (sumTopRight + 2) >> 2
            dc2 = dc0
            dc3 = dc1
        }
        else if hasLeft
        {
            dc0 = (sumTopLeft + 2) >> 2
            dc1 = dc0
            dc2 = (sumBottomLeft + 2) >> 2
            dc3 = dc2
        }
        else
        {
            dc0 = 128
            dc1 = 128
            dc2 = 128
            dc3 = 128
        }

        for row in 8_u64
        {
            for column in 8_u64
            {
                var value = dc3
                if row < 4 and column < 4
                {
                    value = dc0
                }
                else if row < 4
                {
                    value = dc1
                }
                else if column < 4
                {
                    value = dc2
                }

                dst[row * IntraTestStride + column] = cast(u8, value)
            }
        }

    case H264.IntraChromaHorizontal:
        for row in 8_u64
        {
            for column in 8_u64
            {
                dst[row * IntraTestStride + column] = (dst - 1)[row * IntraTestStride]
            }
        }

    case H264.IntraChromaVertical:
        for row in 8_u64
        {
            for column in 8_u64
            {
                dst[row * IntraTestStride + column] = (dst - IntraTestStride)[column]
            }
        }

    case H264.IntraChromaPlane:
        var h = cast(s32, (dst - IntraTestStride)[4]) - cast(s32, (dst - IntraTestStride)[2])
        var v = cast(s32, (dst - 1)[4 * IntraTestStride]) - cast(s32, (dst - 1)[2 * IntraTestStride])
        for k in 2 to 4
        {
            let topRight = cast(s32, (dst - IntraTestStride)[cast(u64, (3 + k))])
            let topLeft  = k == 4 ? cast(s32, (dst - IntraTestStride - 1)[0]) : cast(s32, (dst - IntraTestStride)[cast(u64, (3 - k))])
            h += k * (topRight - topLeft)
            let leftDown = cast(s32, (dst - 1)[cast(u64, (3 + k)) * IntraTestStride])
            let leftUp   = k == 4 ? cast(s32, (dst - IntraTestStride - 1)[0]) : cast(s32, (dst - 1)[cast(u64, (3 - k)) * IntraTestStride])
            v += k * (leftDown - leftUp)
        }

        h = (17 * h + 16) >> 5
        v = (17 * v + 16) >> 5
        var a = 16 * (cast(s32, (dst - 1)[7 * IntraTestStride]) + cast(s32, (dst - IntraTestStride)[7]) + 1) - 3 * (v + h)
        for row in 8_u64
        {
            var b = a
            a += v
            for column in 8_u64
            {
                dst[row * IntraTestStride + column] = H264.clampPixel(b >> 5)
                b += h
            }
        }

    default:
        Swag.require(false)
    }
}

func referenceIntra8x8(mode: u32, dst: [*] u8, hasLeft, hasTop, hasTopLeft, hasTopRight: bool)
{
    var rawTop:  [16] s32
    var rawLeft: [8] s32
    let rawCorner = hasTopLeft ? cast(s32, (dst - IntraTestStride - 1)[0]) : 128
    for row in 8_u64
    {
        rawLeft[row] = hasLeft ? cast(s32, (dst - 1)[row * IntraTestStride]) : 128
    }

    for column in 8_u64
    {
        rawTop[column] = hasTop ? cast(s32, (dst - IntraTestStride)[column]) : 128
    }

    for column in 8_u64 until 16
    {
        if hasTopRight
        {
            rawTop[column] = cast(s32, (dst - IntraTestStride)[column])
        }
        else if hasTop
        {
            rawTop[column] = rawTop[7]
        }
        else
        {
            rawTop[column] = 128
        }
    }

    var top:  [16] u8
    var left: [8] u8
    let corner = cast(u8, ((rawLeft[0] + 2 * rawCorner + rawTop[0] + 2) >> 2))
    top[0] = cast(u8, (((hasTopLeft ? rawCorner : rawTop[0]) + 2 * rawTop[0] + rawTop[1] + 2) >> 2))
    for column in 1_u64 until 15
    {
        top[column] = cast(u8, ((rawTop[column - 1] + 2 * rawTop[column] + rawTop[column + 1] + 2) >> 2))
    }

    top[15] = cast(u8, ((rawTop[14] + 3 * rawTop[15] + 2) >> 2))
    left[0] = cast(u8, (((hasTopLeft ? rawCorner : rawLeft[0]) + 2 * rawLeft[0] + rawLeft[1] + 2) >> 2))
    for row in 1_u64 until 7
    {
        left[row] = cast(u8, ((rawLeft[row - 1] + 2 * rawLeft[row] + rawLeft[row + 1] + 2) >> 2))
    }

    left[7] = cast(u8, ((rawLeft[6] + 3 * rawLeft[7] + 2) >> 2))

    switch mode
    {
    case H264.IntraVertical:
        for row in 8_u64
        {
            for column in 8_u64
            {
                dst[row * IntraTestStride + column] = top[column]
            }
        }

    case H264.IntraHorizontal:
        for row in 8_u64
        {
            for column in 8_u64
            {
                dst[row * IntraTestStride + column] = left[row]
            }
        }

    case H264.IntraDc:
        var sum   = 0_u32
        var count = 0_u32
        if hasTop
        {
            for index in 8_u64
            {
                sum += top[index]
            }

            count += 8
        }

        if hasLeft
        {
            for index in 8_u64
            {
                sum += left[index]
            }

            count += 8
        }

        let value = count == 16 ? cast(u8, ((sum + 8) >> 4)) : (count == 8 ? cast(u8, ((sum + 4) >> 3)) : 128)
        for row in 8_u64
        {
            for column in 8_u64
            {
                dst[row * IntraTestStride + column] = value
            }
        }

    case H264.IntraDownLeft:
        for row in 8_u64
        {
            for column in 8_u64
            {
                let diag  = row + column
                let value = diag == 14 ? (cast(s32, top[14]) + 3 * cast(s32, top[15]) + 2) >> 2 : (cast(s32, top[diag]) + 2 * cast(s32, top[1 + diag]) + cast(s32, top[2 + diag]) + 2) >> 2
                dst[row * IntraTestStride + column] = cast(u8, value)
            }
        }

    case H264.IntraDownRight:
        for row in 8_s64
        {
            for column in 8_s64
            {
                let diag = column - row
                var value: s32
                if diag >= 1
                {
                    let first  = diag == 1 ? corner : top[cast(u64, diag) - 2]
                    let second = top[cast(u64, diag) - 1]
                    let third  = top[cast(u64, diag)]
                    value = (cast(s32, first) + 2 * cast(s32, second) + cast(s32, third) + 2) >> 2
                }
                else if diag == 0
                {
                    value = (cast(s32, left[0]) + 2 * cast(s32, corner) + cast(s32, top[0]) + 2) >> 2
                }
                else
                {
                    let distance = cast(u64, -diag)
                    let first    = left[distance]
                    let second   = left[distance - 1]
                    let third    = distance == 1 ? corner : left[distance - 2]
                    value = (cast(s32, first) + 2 * cast(s32, second) + cast(s32, third) + 2) >> 2
                }

                dst[cast(u64, row) * IntraTestStride + cast(u64, column)] = cast(u8, value)
            }
        }

    case H264.IntraVerticalRight:
        var topRef:  [18] s32
        var leftRef: [10] s32
        topRef[0]  = left[0]
        topRef[1]  = corner
        leftRef[0] = top[0]
        leftRef[1] = corner
        for index in 16_u64
        {
            topRef[2 + index] = top[index]
        }

        for index in 8_u64
        {
            leftRef[2 + index] = left[index]
        }

        for row in 8_s64
        {
            for column in 8_s64
            {
                let z = 2 * column - row
                var value: s32
                if z >= 0 and z & 1 == 0
                {
                    let k = cast(u64, (column - (row >> 1)))
                    value = (topRef[k + 1] + topRef[k + 2] + 1) >> 1
                }
                else if z >= -1
                {
                    let k = cast(u64, (column - (row >> 1)))
                    value = (topRef[k] + 2 * topRef[k + 1] + topRef[k + 2] + 2) >> 2
                }
                else
                {
                    let e = cast(u64, (row - 2 * column))
                    value = (leftRef[e + 1] + 2 * leftRef[e] + leftRef[e - 1] + 2) >> 2
                }

                dst[cast(u64, row) * IntraTestStride + cast(u64, column)] = cast(u8, value)
            }
        }

    case H264.IntraHorizontalDown:
        var topRef:  [18] s32
        var leftRef: [10] s32
        topRef[0]  = left[0]
        topRef[1]  = corner
        leftRef[0] = top[0]
        leftRef[1] = corner
        for index in 16_u64
        {
            topRef[2 + index] = top[index]
        }

        for index in 8_u64
        {
            leftRef[2 + index] = left[index]
        }

        for row in 8_s64
        {
            for column in 8_s64
            {
                let z = 2 * row - column
                var value: s32
                if z >= 0 and z & 1 == 0
                {
                    let k = cast(u64, (row - (column >> 1)))
                    value = (leftRef[k + 1] + leftRef[k + 2] + 1) >> 1
                }
                else if z >= -1
                {
                    let k = cast(u64, (row - (column >> 1)))
                    value = (leftRef[k] + 2 * leftRef[k + 1] + leftRef[k + 2] + 2) >> 2
                }
                else
                {
                    let e = cast(u64, (column - 2 * row))
                    value = (topRef[e + 1] + 2 * topRef[e] + topRef[e - 1] + 2) >> 2
                }

                dst[cast(u64, row) * IntraTestStride + cast(u64, column)] = cast(u8, value)
            }
        }

    case H264.IntraVerticalLeft:
        for row in 8_u64
        {
            for column in 8_u64
            {
                let k     = column + (row >> 1)
                let value = row & 1 == 0 ? (cast(s32, top[k]) + cast(s32, top[1 + k]) + 1) >> 1 : (cast(s32, top[k]) + 2 * cast(s32, top[1 + k]) + cast(s32, top[2 + k]) + 2) >> 2
                dst[row * IntraTestStride + column] = cast(u8, value)
            }
        }

    case H264.IntraHorizontalUp:
        for row in 8_u64
        {
            for column in 8_u64
            {
                let z = column + 2 * row
                var value: s32
                if z > 13
                {
                    value = left[7]
                }
                else if z == 13
                {
                    value = (cast(s32, left[6]) + 3 * cast(s32, left[7]) + 2) >> 2
                }
                else if z & 1 == 0
                {
                    value = (cast(s32, left[row + (column >> 1)]) + cast(s32, left[1 + row + (column >> 1)]) + 1) >> 1
                }
                else
                {
                    value = (cast(s32, left[row + (column >> 1)]) + 2 * cast(s32, left[1 + row + (column >> 1)]) + cast(s32, left[2 + row + (column >> 1)]) + 2) >> 2
                }

                dst[row * IntraTestStride + column] = cast(u8, value)
            }
        }

    default:
        Swag.require(false)
    }
}

func initializeIntraBuffers(expected, actual: [*] u8)
{
    for index in 1024
    {
        let value = cast(u8, ((index * 37 + 11) & 255))
        expected[index] = value
        actual[index]   = value
    }
}

#test
{
    const Availability = [false, true]
    const IntraModes   = [H264.IntraVertical, H264.IntraHorizontal, H264.IntraDc, H264.IntraDownLeft, H264.IntraDownRight, H264.IntraVerticalRight, H264.IntraHorizontalDown, H264.IntraVerticalLeft, H264.IntraHorizontalUp]
    const Modes        = [H264.Intra16Vertical, H264.Intra16Horizontal, H264.Intra16Dc, H264.Intra16Plane]
    var expected: [1024] u8
    var actual:   [1024] u8

    for mode in IntraModes
    {
        for hasLeft in Availability
        {
            for hasTop in Availability
            {
                for hasTopRight in Availability
                {
                    for hasCorner in Availability
                    {
                        initializeIntraBuffers(expected.buffer, actual.buffer)
                        referenceIntra4x4(mode, expected.buffer + 33, hasLeft, hasTop, hasCorner, hasTopRight)
                        H264.intraPredict4x4(mode, actual[0 until actual.count], IntraTestStride, hasLeft, hasTop, hasCorner, hasTopRight)
                        Swag.require(Slice.equals(expected, actual))
                    }
                }
            }
        }
    }

    for mode in Modes
    {
        for hasLeft in Availability
        {
            for hasTop in Availability
            {
                initializeIntraBuffers(expected.buffer, actual.buffer)
                referenceIntra16x16(mode, expected.buffer + 33, hasLeft, hasTop)
                H264.intraPredict16x16(mode, actual[0 until actual.count], IntraTestStride, hasLeft, hasTop)
                Swag.require(Slice.equals(expected, actual))
            }
        }
    }

    const ChromaModes = [H264.IntraChromaDc, H264.IntraChromaHorizontal, H264.IntraChromaVertical, H264.IntraChromaPlane]
    for mode in ChromaModes
    {
        for hasLeft in Availability
        {
            for hasTop in Availability
            {
                initializeIntraBuffers(expected.buffer, actual.buffer)
                referenceIntraChroma(mode, expected.buffer + 33, hasLeft, hasTop)
                H264.intraPredictChroma(mode, actual[0 until actual.count], IntraTestStride, hasLeft, hasTop)
                Swag.require(Slice.equals(expected, actual))
            }
        }
    }

    for mode in IntraModes
    {
        for hasLeft in Availability
        {
            for hasTop in Availability
            {
                for hasTopLeft in Availability
                {
                    for hasTopRight in Availability
                    {
                        initializeIntraBuffers(expected.buffer, actual.buffer)
                        referenceIntra8x8(mode, expected.buffer + 33, hasLeft, hasTop, hasTopLeft, hasTopRight)
                        H264.intraPredict8x8(mode, actual[0 until actual.count], IntraTestStride, hasLeft, hasTop, hasTopLeft, hasTopRight)
                        Swag.require(Slice.equals(expected, actual))
                    }
                }
            }
        }
    }
}

// Chroma plane extrapolation reaches both byte limits for steep edges.
#test
{
    var expected: [1024] u8
    var actual:   [1024] u8
    for height in [8_s32, 16_s32]
    {
        let centreY = height / 2 - 1
        for direction in 4_u32
        {
            initializeIntraBuffers(expected.buffer, actual.buffer)
            let dst  = actual.buffer + 33
            let src  = expected.buffer + 33
            let top  = dst - IntraTestStride
            let left = dst - 1
            for position in 8_s32
            {
                top[position] = ((position < 3) == (direction & 1 == 0)) ? 0_u8 : 255_u8
            }

            for position in height
            {
                left[cast(u64, position) * IntraTestStride] = ((position < centreY) == (direction & 2 == 0)) ? 0_u8 : 255_u8
            }

            let corner = direction & 1 == 0 ? 0_u8 : 255_u8
            (top - 1)[0] = corner
            Memory.copy(expected.buffer, actual.buffer, actual.count)
            var h, v: s32
            for distance in 1 to 4
            {
                let a = cast(s32, top[3 + distance])
                let b = distance == 4 ? cast(s32, corner) : cast(s32, top[3 - distance])
                h += distance * (a - b)
            }

            for distance in 1 to centreY + 1
            {
                let a = cast(s32, left[cast(u64, (centreY + distance)) * IntraTestStride])
                let b = distance == centreY + 1 ? cast(s32, corner) : cast(s32, left[cast(u64, (centreY - distance)) * IntraTestStride])
                v += distance * (a - b)
            }

            h = (17 * h + 16) >> 5
            v = height == 8 ? (17 * v + 16) >> 5 : (5 * v + 32) >> 6
            let intercept = 16 * (cast(s32, top[7]) + cast(s32, left[cast(u64, (height - 1)) * IntraTestStride]) + 1)
            for row in height
            {
                for column in 8_s32
                {
                    let value = intercept + (column - 3) * h + (row - centreY) * v
                    src[cast(u64, row) * IntraTestStride + cast(u64, column)] = H264.clampPixel(value >> 5)
                }
            }

            if height == 8
            {
                H264.intraPredictChroma(H264.IntraChromaPlane, actual[0 until actual.count], IntraTestStride, true, true)
            }
            else
            {
                H264.intraPredictChroma422(H264.IntraChromaPlane, actual[0 until actual.count], IntraTestStride, true, true)
            }

            Swag.require(Slice.equals(expected, actual))
        }
    }
}

// A CABAC 8x8 block uses its total nonzero count. Check none, DC, a single
// non-DC coefficient and mixed residuals over every mode and reference layout.
#test
{
    var expected, actual: [1024] u8
    const DcValues: [13] s16 = [-32768, -16400, -97, -33, -32, -31, 0, 31, 32, 97, 32735, 32736, 32767]
    for mode in 9_u32
    {
        for mask in 16_u32
        {
            let hasLeft     = (mask & 1) != 0
            let hasTop      = (mask & 2) != 0
            let hasCorner   = (mask & 4) != 0
            let hasTopRight = (mask & 8) != 0
            for sample in 18_u64
            {
                var coeffs: [64] s16
                var count = 0_u8
                if sample < DcValues.count
                {
                    coeffs[0] = DcValues[sample]
                    count     = coeffs[0] == 0 ? 0 : 1
                }
                else
                {
                    let ac = sample - DcValues.count
                    coeffs[1 + ac * 15] = ac & 1 != 0 ? 211 : -317
                    count = 1
                    if ac >= 2
                    {
                        coeffs[0] = ac == 3 ? 0 : 491
                        coeffs[9] = -133
                        count     = ac == 3 ? 2 : 3
                    }
                }

                initializeIntraBuffers(expected.buffer, actual.buffer)
                referenceIntra8x8(mode, expected.buffer + 33, hasLeft, hasTop, hasCorner, hasTopRight)
                H264.addIdct8x8(expected[33 until expected.count], IntraTestStride, coeffs)
                H264.reconstructIntra8Cabac(mode, actual[0 until actual.count], IntraTestStride, hasLeft, hasTop, hasCorner, hasTopRight, count, coeffs)
                Swag.require(Slice.equals(expected, actual))
            }
        }
    }
}

// Inter prediction can carry arbitrary values in every row before adding the same DC.
#test
{
    var expected, actual: [1024] u8
    var coeffs: [64] s16
    for value in [-32768_s32, -33, 0, 1, 32, 32735, 32736, 32767]
    {
        initializeIntraBuffers(expected.buffer, actual.buffer)
        coeffs[0] = cast(s16, value)
        H264.addIdct8x8(expected[33 until expected.count], IntraTestStride, coeffs)
        H264.addCabacResidual8x8(actual[33 until actual.count], IntraTestStride, value == 0 ? 0 : 1, coeffs)
        Swag.require(Slice.equals(expected, actual))
    }
}
