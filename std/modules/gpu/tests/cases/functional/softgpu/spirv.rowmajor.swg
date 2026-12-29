#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core

// A column of a row-major matrix, read and written through a pointer to it. The input holds its
// index in each word, as a float: `a` in the words 0 to 7, `b` from the word 8.
#test
{
    var input: [40] u32
    for i in 40
    {
        input[i] = cast #bit (u32, cast(f32, i))
    }

    let got = runWords("row-major.spv", input, 44)
    var expected: [44] f32
    expected[2]  = 1     // Column 2 of `a` takes its column 1.
    expected[6]  = 5
    expected[25] = 11     // Column 1 of `b[1]` takes column 3 of `b[0]`.
    expected[29] = 15
    expected[33] = 19
    expected[37] = 23
    expected[14] = 100     // Row 1 of column 2 of `b[0]`.
    for i in 4_u32
    {
        expected[40 + i] = cast(f32, 24 + i * 4 + 2 * (27 + i * 4))
    }

    for i in 44
    {
        Swag.require(got[i] == cast #bit (u32, expected[i]))
    }
}
