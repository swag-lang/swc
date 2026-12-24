#global private

// The byte a compare and a widened shift share. The compare that tests the byte loads it for
// both, and the shift then runs at 32 bits because the register above the byte is clear: the
// extension that clears it has to outlive the rewrite, whatever the register held before.

struct Header
{
    pad:      [96] u8
    depth:    u8
    channels: u32
}

struct Rows
{
    header: Header
    last:   u64
}

impl Rows
{
    #[Swag.Optimize(true), Swag.NoInline]
    mtd restore(height: u32, input, output: [*] u8, rowBytes: u64, rowStep: s64, pixelBytes: u64)->bool
    {
        .last = pixelBytes
        return input != output and height != 0 and rowBytes != 0 and rowStep != 0
    }

    #[Swag.Optimize(true), Swag.NoInline]
    mtd restoreRows(height: u32, input, output: [*] u8, rowBytes: u64, rowStep: s64)->bool
    {
        let pixelBytes = .header.depth < 8 ? 1_u64 : cast(u64, .header.channels) * (.header.depth / 8)
        return .restore(height, input, output, rowBytes, rowStep, pixelBytes)
    }

    #[Swag.Optimize(true), Swag.NoInline]
    mtd stride(width: u32)->u64
    {
        if .header.depth < 8
        {
            return cast(u64, ((.header.channels * width * .header.depth) + 7)) / 8
        }

        return cast(u64, .header.channels) * width * (.header.depth / 8)
    }
}

// Leaves wide values in every register a call may clobber.
#[Swag.Optimize(true), Swag.NoInline]
func fillRegisters(words: [..] const u64, rounds: u64)->u64
{
    var a = words[0]
    var b = words[1]
    var c = words[2]
    var d = words[3]
    var e = words[4]
    var f = words[5]
    var g = words[6]
    var h = words[7]
    for i in rounds
    {
        a ^= b ^ ~i
        b ^= c ^ ~a
        c ^= d ^ ~b
        d ^= e ^ ~c
        e ^= f ^ ~d
        f ^= g ^ ~e
        g ^= h ^ ~f
        h ^= a ^ ~g
    }

    return a ^ b ^ c ^ d ^ e ^ f ^ g ^ h
}

const Depths: [8] u8 = [1, 2, 4, 8, 16, 24, 128, 255]

#test
{
    var rows:  Rows
    var bytes: [16] u8
    var words: [12] u64
    for i in 12
    {
        words[i] = 0xF1E2D3C4B5A69788 ^ (cast(u64, i) * 0x0101010101010101)
    }

    var mixed = 0_u64
    for depth in Depths
    {
        for channelIndex in 4
        {
            let channels = cast(u32, channelIndex) + 1
            rows.header.depth    = depth
            rows.header.channels = channels
            mixed ^= fillRegisters(words, 3)
            Swag.require(rows.restoreRows(2, ref bytes[0], ref bytes[8], 8, -8))
            let whole = cast(u64, depth) >> 3
            Swag.require(rows.last == (depth < 8 ? 1_u64 : cast(u64, channels) * whole))
            mixed ^= fillRegisters(words, 5)
            let expected = depth < 8 ? (cast(u64, channels) * 5 * depth + 7) >> 3 : cast(u64, channels) * 5 * whole
            Swag.require(rows.stride(5) == expected)
        }
    }

    Swag.require(mixed == 0)
}
