#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core

#test
{
    // outb.r[i] = inb.a[i] * 2.0 + 1.0 with four invocations.
    var input: [4] u32 = [0x3F800000, 0x40000000, 0xBF800000, 0x00000000]
    let got = runWords("outp.spv", input, 4)
    requireWords(got.toSlice(), [0x40400000, 0x40A00000, 0xBF800000, 0x3F800000])
}
