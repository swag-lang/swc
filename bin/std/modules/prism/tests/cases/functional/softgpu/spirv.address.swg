#global namespace SoftGpu.SoftGpuTests

using Swag, Core

// Device addresses of the test buffers, above and below the first four gigabytes.
const NodesAddress  = 0x1_0000_0000_u64
const ShapesAddress = 0x2_FFFF_FFC0_u64
const WordsAddress  = 0x4000_0100_u64

func low(address: u64)->u32  => cast(u32, address & 0xFFFF_FFFF)
func high(address: u64)->u32 => cast(u32, address >> 32)

// Runs `buffer-reference.comp`: a list of three nodes out of order, and a structure that crosses a multiple of four
// gigabytes.
func runAddresses(checked: bool)
{
    var binds  = TestBindings{}
    let second = NodesAddress + 16
    let third  = NodesAddress + 32
    let nodes  = binds.addBuffer(0, 10, 0, [low(third), high(third), 1, 0,
                                            0, 0, 2, 0,
                                            low(second), high(second), 3, 0])
    let shapes = binds.addBuffer(0, 11, 0, [bits(1), bits(2), bits(3), bits(4), bits(5), bits(6), bits(7), bits(8),
                                            0, 20, 21, 22, 5, 0, 0, 0,
                                            0, 0])
    let words = binds.addBuffer(0, 12, 0, [100, 200, 300, 400])
    binds.setAddress(nodes, NodesAddress)
    binds.setAddress(shapes, ShapesAddress)
    binds.setAddress(words, WordsAddress)
    let out = binds.addBuffer(0, 0, 0, [low(WordsAddress), high(WordsAddress), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    binds.setPush([low(NodesAddress), high(NodesAddress), low(ShapesAddress), high(ShapesAddress)])

    var module = checked ? loadCheckedModule("buffer-reference.spv") : loadModule("buffer-reference.spv")
    module.runCompute(unwrap module.entry("main"), ref binds, [2, 1, 1])
    requireNoFault(ref module)

    let results: [11] u32 = [132, bits(3), bits(6), bits(65), 22, 207, 4, 1, 107, 3, 1]
    for i in 11_u32
    {
        Swag.require(binds.word(out, 2 + i) == results[i])
    }

    // The matrix of columns is transposed, and one element of the matrix of rows is written.
    let left: [18] u32 = [bits(1), bits(3), bits(2), bits(4), bits(5), bits(6), bits(9), bits(8),
                          6, 20, 21, 22, 5, 4, 50, 51, 52, 53]
    for i in 18_u32
    {
        Swag.require(binds.word(shapes, i) == left[i])
    }

    for i in 4_u32
    {
        Swag.require(binds.word(words, i) == (i + 1) * 100 + 7)
    }
}

#test
{
    runAddresses(false)
    runAddresses(true)
}

// Any other addressing model is refused.
#test
{
    var words = loadWords("buffer-reference.spv")
    for i in 5 until words.count
    {
        if words[i] == ((3_u32 << 16) | 14) and words[i + 1] == 5348
        {
            words[i + 1] = 2     // Physical64, the one of OpenCL.
            break
        }
    }

    Swag.require(parseFailure(words.toSlice()).contains("PhysicalStorageBuffer64 addressing models"))
}

// Runs a case of `buffer-reference-fault.comp` on a buffer of four words at `WordsAddress`.
func runAddressFault(address: u64, which: u32, result: *u32)->SoftGpu.Spirv.Module
{
    var binds = TestBindings{}
    let words = binds.addBuffer(0, 1, 0, [10, 11, 12, 13])
    let out   = binds.addZeroBuffer(0, 0, 0, 1)
    binds.setAddress(words, WordsAddress)
    binds.setPush([low(address), high(address), which, 0])
    var module = loadCheckedModule("buffer-reference-fault.spv")
    module.runCompute(unwrap module.entry("main"), ref binds, [1, 1, 1])
    deref result = binds.word(out, 0)
    return module
}

// An address in no buffer reads zero, ignores a write and is reported once, as is one that is not aligned.
#test
{
    var value = 0_u32
    for which in 3_u32
    {
        requireNoFault(runAddressFault(WordsAddress + 8, which, ref value))
        Swag.require(value == (which == 1 ? 0_u32 : 12))
        for address in [0_u64, WordsAddress - 8, WordsAddress + 16, WordsAddress + 0x1_0000_0000]
        {
            let module = runAddressFault(address, which, ref value)
            Swag.require(value == 0)
            Swag.require(module.faults().count == 1)
            Swag.require(module.faults()[0].kind == .Index)
            Swag.require(module.faults()[0].message().contains("an address that no buffer holds"))
        }
    }

    let module = runAddressFault(WordsAddress + 4, 0, ref value)
    Swag.require(value == 11)
    Swag.require(module.faults().count == 1)
    Swag.require(module.faults()[0].message().contains("address 40000104 is not a multiple of 8"))
}

// The members of 8, 16 and 64 bits of a buffer that is reached by its address.
#test
{
    func halves(low, high: u32)->u32 => (low & 0xFFFF) | (high << 16)

    func members(a, b, c0, c1: u32, d: f64, e: s64, next: u64)->[20] u32
    {
        let dBits  = cast #bit (u64, d)
        let eBits  = cast #bit (u64, e)
        let matrix = [cast #bit (u64, 1.0_f64), cast #bit (u64, 2.5_f64), cast #bit (u64, 3.0_f64), cast #bit (u64, 4.0_f64)]
        return [halves(a, b), halves(c0, c1), low(dBits), high(dBits),
                halves(0xFFFF, 0xFFFE), halves(0xFED4, 4), 0, 0,
                low(matrix[0]), high(matrix[0]), low(matrix[1]), high(matrix[1]),
                low(matrix[2]), high(matrix[2]), low(matrix[3]), high(matrix[3]),
                low(eBits), high(eBits), low(next), high(next)]
    }

    for checked in [false, true]
    {
        var module = checked ? loadCheckedModule("typed-address.spv") : loadModule("typed-address.spv")
        var binds  = TestBindings{}
        let out    = binds.addZeroBuffer(0, 0, 0, 6)
        let root   = binds.addBuffer(0, 1, 0, members(3, 7, 0x3E00, 0x4000, 1.25, -5000000000, ShapesAddress))
        let other  = binds.addZeroBuffer(0, 2, 0, 20)
        binds.setAddress(root, NodesAddress)
        binds.setAddress(other, ShapesAddress)
        binds.setPush([low(NodesAddress), high(NodesAddress)])
        module.runCompute(unwrap module.entry("main"), ref binds, [1, 1, 1])
        requireNoFault(ref module)
        let results: [6] u32 = [10, 0xFFFF_FED4, bits(3), bits(3.75), 0xFFFF_FFFE, 7]
        for i in 6_u32
        {
            Swag.require(binds.word(out, i) == results[i])
        }

        let left = members(10, 10000, 0x4000, 0x3E00, 0.625, 5000000000, NodesAddress)
        for i in 20_u32
        {
            Swag.require(binds.word(other, i) == left[i])
        }
    }
}
