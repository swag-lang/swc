#global private

using Swag, Core, Core.Errors

// Fixtures were made with a forward transform in full physical coordinates and mirrored edges.
// Both tiles use the same samples but their absolute origins give different subband layouts.
#test
{
    const Expected: [15] s32 = [-12, 4, 17, -10, 3, 0, -2, 6, 8, 24, 7, 0, -9, 3, 5]
    var odd:  [15] s32 = [7, 10, -1, 4, 12, 6, -14, -18, 17, -3, 0, -12, 5, -13, -14]
    var even: [15] s32 = [-5, 21, -3, -2, -7, -8, 10, -27, 7, -13, 10, -10, -13, 6, 12]
    expect Jp2.inverse53(odd, 5, 3, 3, 1, 2)
    expect Jp2.inverse53(even, 5, 3, 8, 1, 2)
    Swag.require(Memory.compare(odd.buffer, Expected.buffer, #sizeof(Expected)) == 0)
    Swag.require(Memory.compare(even.buffer, Expected.buffer, #sizeof(Expected)) == 0)
}

#test
{
    const Expected: [15] f32 = [-12, 4, 17, -10, 3, 0, -2, 6, 8, 24, 7, 0, -9, 3, 5]
    var data: [15] f32 = [3.4062500, -5.5631213, -14.2730951, 17.8207245, 16.7975254,
                          1.3209512, 3.6720781, 11.1559534, -10.3872147, 7.9525962,
                          -1.5533712, 11.9283714, 9.3869686, -2.8145552, 7.7421422]
    expect Jp2.inverse97(data, 5, 3, 5, 6, 2)
    for i in data.count
    {
        Swag.require(Math.abs(data[i] - Expected[i]) <= 0.00005_f32)
    }
}

// A one-sample high-pass axis divides by two. Its low-resolution band is empty.
#test
{
    var integer: [1] s32 = [-36]
    var real:    [1] f32 = [10.5]
    expect Jp2.inverse53(integer, 1, 1, 287, 73, 32)
    expect Jp2.inverse97(real, 1, 1, 1, 3, 8)
    Swag.require(integer[0] == -9 and real[0] == 2.625_f32)

    var noDecomposition: [1] s32 = [Swag.S32.Min]
    expect Jp2.inverse53(noDecomposition, 1, 1, 1, 1, 0)
    Swag.require(noDecomposition[0] == Swag.S32.Min)
}

#test
{
    var values: [2] s32 = [Swag.S32.Max, Swag.S32.Min]
    var error:  Swag.Error
    catch { try Jp2.inverse53(values, 3, 1, 0, 0, 1) } into error
    Swag.require(error.value() is InvalidFormatError)
    catch { try Jp2.inverse53(values, 2, 1, 0, 0, 33) } into error
    Swag.require(error.value() is InvalidFormatError)
    catch { try Jp2.inverse53(values, 2, 1, 0, 0, 1) } into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    // The high-pass pair sums above s32.Max, while the rounded lifting result fits.
    var wide: [8] s32 = [0, 0, 0, 0, Swag.S32.Max, Swag.S32.Max, 0, 0]
    expect Jp2.inverse53(wide, 4, 2, 0, 0, 1)
    for i in 4
    {
        Swag.require(wide[i] == -1073741824 and wide[4 + i] == 1073741823)
    }

    var overflow: [8] s32 = [Swag.S32.Max, Swag.S32.Max, 0, 0, Swag.S32.Min, Swag.S32.Min, 0, 0]
    var error:    Swag.Error
    catch { try Jp2.inverse53(overflow, 4, 2, 0, 0, 1) } into error
    Swag.require(error.value() is InvalidFormatError)
}

// A wide, odd-origin tile spans four SIMD vectors and a column tail.
#test
{
    var coefficients: [51] s32 = [
        12, 10, 27, -41, -55, -7, 33, -8, 53, -98, 34, 35, 34, 34, 8, -19, 42,
        -42, -45, 87, 61, -149, 9, 9, 33, -198, 0, -105, -211, -105, -105, -211, 0, -13,
        26, -182, 29, 55, -156, 81, -78, -23, -13, 106, -105, 0, -105, -105, -105, 0, 13]
    expect Jp2.inverse53(coefficients, 17, 3, 5, 7, 2)
    for i in coefficients.count
    {
        let sample = cast(s32, (i * 73 + i * i * 19) % 211) - 105
        Swag.require(coefficients[i] == sample)
    }
}

// Workers split the rows and columns of a level. The odd origin and size leave tails in every band.
#test
{
    const Width  = 517
    const Height = 303
    var serial, shared: Array!{s32}
    serial.resize(Width * Height)
    for ref value, i in serial
    {
        deref value = cast(s32, (i * 73 + i * i * 19) % 1021) - 510
    }

    shared = serial
    expect Jp2.inverse53(serial.toSlice(), Width, Height, 5, 7, 5)
    expect Jp2.inverse53(shared.toSlice(), Width, Height, 5, 7, 5, useWorkers: true)
    Swag.require(Slice.equals(serial.toSlice(), shared.toSlice()))

    // The last column overflows, in a band of its own.
    for y in 4
    {
        shared[y * Width + Width / 2]                = y & 1 ? Swag.S32.Min : Swag.S32.Max
        shared[(y + Height / 2) * Width + Width / 2] = y & 1 ? Swag.S32.Max : Swag.S32.Min
        shared[y * Width + Width - 1]                = Swag.S32.Min
        shared[(y + Height / 2) * Width + Width - 1] = Swag.S32.Max
    }

    var error: Swag.Error
    catch { try Jp2.inverse53(shared.toSlice(), Width, Height, 5, 7, 1, useWorkers: true) } into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    const Width  = 517
    const Height = 303
    var serial, shared: Array!{f32}
    serial.resize(Width * Height)
    for ref value, i in serial
    {
        deref value = cast(f32, (i * 73 + i * i * 19) % 1021) * 0.37_f32 - 190
    }

    shared = serial
    expect Jp2.inverse97(serial.toSlice(), Width, Height, 6, 3, 5)
    expect Jp2.inverse97(shared.toSlice(), Width, Height, 6, 3, 5, useWorkers: true)
    Swag.require(Slice.equals(serial.toSlice(), shared.toSlice()))
}
