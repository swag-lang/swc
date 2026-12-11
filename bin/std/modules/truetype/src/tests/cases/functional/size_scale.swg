#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

#test
{
    let bytes = loadFontBytes("arial-regular.ttf")
    let face  = expect Face.load(bytes.toSlice())
    defer face.destroy()

    expect face.setPixelSize(12, 24)
    Swag.require(expect face.size.scaleHorizontal(1000) == expect scale26_6(1000, 12, face.unitsPerEm))
    Swag.require(expect face.size.scaleVertical(1000) == expect scale26_6(1000, 24, face.unitsPerEm))
    Swag.require(expect face.size.scaleHorizontal(-500) == expect scale26_6(-500, 12, face.unitsPerEm))
    Swag.require(expect face.size.scaleVertical(0) == expect scale26_6(0, 24, face.unitsPerEm))
}

#test
{
    let bytes = loadFontBytes("arial-regular.ttf")
    let face  = expect Face.load(bytes.toSlice())
    defer face.destroy()

    var outcome: Swag.Error
    discard catch face.size.scaleHorizontal(1000) into outcome
    Swag.require(outcome.value() != null)

    expect face.setPixelSize(65535, 65535)
    outcome = {}
    discard catch face.size.scaleHorizontal(Swag.S32.Max) into outcome
    Swag.require(outcome.value() != null)

    outcome = {}
    discard catch face.size.scaleVertical(Swag.S32.Min) into outcome
    Swag.require(outcome.value() != null)
}

// The reciprocal and division paths must round identically at signed limits.
#test
{
    const Units:       [8] u16  = [1, 16, 51, 1000, 1024, 2048, 16384, Swag.U16.Max]
    const PixelSizes:  [5] u32  = [1, 24, 64, 4096, Swag.U16.Max]
    const Coordinates: [13] s32 = [Swag.S32.Min, -32768, -1023, -51, -2, -1, 0, 1, 2, 51, 1023, 32767, Swag.S32.Max]
    for units in Units
    {
        for size in PixelSizes
        {
            let scale = expect PointScale.create(units, cast(u16, size))
            for coordinate in Coordinates
            {
                var direct, fixed: s32
                var directError, fixedError: Swag.Error
                catch { direct = try scale26_6(coordinate, size, units) } into directError
                catch { fixed = try scale.apply(coordinate) } into fixedError
                Swag.require(directError.isEmpty() == fixedError.isEmpty())
                if directError.isEmpty()
                {
                    Swag.require(direct == fixed)
                }
            }
        }
    }
}

// A face that switches between non-square sizes must prepare both point scales again.
#test
{
    const SinglePoint = [0_u8, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x37, 5, 7]
    var faceData: FaceImpl
    faceData.unitsPerEm = 64
    for width in [10_u16, 20, 10]
    {
        let height = cast(u16, 30 - width)
        faceData.outlinePoints.clear()
        faceData.outlineTags.clear()
        faceData.outlineContours.clear()
        expect appendSimpleGlyph(ref faceData, SinglePoint, width, height)
        Swag.require(faceData.outlinePoints.count == 1)
        Swag.require(faceData.outlinePoints[0].x == cast(s32, width) * 5)
        Swag.require(faceData.outlinePoints[0].y == cast(s32, height) * 7)
    }
}

// A group still uses exact scaling at half units, large coordinates and the s32 limit.
#test
{
    let halfScale = expect PointScale.create(128, 1)
    let halves    = expect halfScale.applyFour(cast(Math.Simd.S32x4, [-3_s32, -1, 1, 3]))
    Swag.require(halves[0] == -2 and halves[1] == -1 and halves[2] == 1 and halves[3] == 2)

    let wideScale = expect PointScale.create(Swag.U16.Max, 64)
    let values    = cast(Math.Simd.S32x4, [Swag.S32.Min, -32769_s32, 32769, Swag.S32.Max])
    let scaled    = expect wideScale.applyFour(values)
    for index in 4
    {
        Swag.require(scaled[index] == expect wideScale.apply(values[index]))
    }

    let largeScale = expect PointScale.create(16, Swag.U16.Max)
    var rejected: Swag.Error
    discard catch largeScale.applyFour(cast(Math.Simd.S32x4, [0_s32, 0, -8193, 0])) into rejected
    Swag.require(rejected.value() != null)
}
