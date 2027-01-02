#global #[Swag.StrictSafety]
#global private

using Core

// A vectorized loop reads every other number of a constant table, with an instruction that reads the memory and
// ends with an immediate byte. The distance to the table must count that byte.
private const Source = """

    func kernel(bands: [..] const f64, stride: u64)
    {
        const BitReverse: [16] u32 = [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15]
        var real, imaginary: [16] f64
        for index in 16_u32
        {
            let even     = bands[2 * index * stride]
            let odd      = bands[(31 - 2 * index) * stride]
            let reversed = BitReverse[index]
            real[reversed]      = even
            imaginary[reversed] = odd
        }

        fftStage(ref real, ref imaginary)
        var h = 0.0_f64
        for i in 16 { h += real[i] * cast(f64, i + 2) }
        Swag.print(h, "\\n")
    }

    private func fftStage(real, imaginary: *[16] f64)
    {
        const Cosines: [8] f64 = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0]
        const Sines: [8] f64 = [0.5, 1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5]
        for group in 2
        {
            let start = group * 8
            for index in 4_u32
            {
                let cosine    = Cosines[index * 2]
                let sine      = Sines[index * 2]
                let first     = cast(u32, start) + index
                let second    = first + 4
                let rightReal = (deref real)[second] * cosine - (deref imaginary)[second] * sine
                let rightImag = (deref real)[second] * sine + (deref imaginary)[second] * cosine
                (deref real)[second]      = (deref real)[first] - rightReal
                (deref imaginary)[second] = (deref imaginary)[first] - rightImag
                (deref real)[first]       += rightReal
                (deref imaginary)[first]  += rightImag
            }
        }
    }

    #main
    {
        var bands: [64] f64
        for i in 64 { bands[i] = cast(f64, i + 1) }
        kernel(bands, 2)
    }

    """

#test
{
    var work: DriverWorkspace
    work.add("a.swgs", Source)
    work.require("a.swgs", "1208.0\nexit 0\n")
}
