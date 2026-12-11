#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// Alternate DCT sizes and active axes on one decoder. Each pass must read only
// the intermediate samples written for the current transform.
#test
{
    var sps:     Hevc.Sps
    var pps:     Hevc.Pps
    var decoder: Hevc.Decoder
    decoder.activeSps = ref sps
    decoder.activePps = ref pps
    for basis in 32_u32
    {
        for sample in 32_u32
        {
            decoder.transformMatrix[basis * 32 + sample] = Hevc.TransMatrix32[basis, sample]
        }
    }

    for bitDepth in [8_u32, 10, 12]
    {
        sps.bitDepthLuma = bitDepth
        let shift       = 20 - bitDepth
        let rounding    = 1_s32 << (shift - 1)
        for index in 8_u32
        {
            let log2Size = 4 + (index & 1)
            let size     = 1_u32 << log2Size
            let last     = 1_u32 << (size - 1)
            let all      = cast(u32, ((1_u64 << size) - 1))
            let basis    = 32 / size
            let shape    = index >> 1

            decoder.coefficientColumns = shape == 1 ? last : shape == 3 ? last | 2 : all
            for x in size
            {
                let column = (decoder.coefficientColumns & (1_u32 << x)) != 0
                let rows   = shape == 2 ? last : shape == 3 ? last | 4 : all
                decoder.coefficientRows[x] = column ? rows : 0
                for y in size
                {
                    let active = (decoder.coefficientRows[x] & (1_u32 << y)) != 0
                    let level  = cast(s16, ((3 * x + 7 * y) % 17)) - 8
                    decoder.coefficients[y * size + x] = active ? level : 0
                }
            }

            var block: Hevc.TransformBlock
            block.size     = size
            block.log2Size = log2Size
            block.lastX    = size - 1
            block.lastY    = size - 1
            block.qp       = 20
            decoder.reconstructResidual(ref block)

            var intermediate: [32 * 32] s16
            for x in size
            {
                for y in size
                {
                    var sum = 0_s32
                    for k in size
                    {
                        sum += cast(s32, decoder.coefficients[k * size + x]) * cast(s32, Hevc.TransMatrix32[k * basis, y])
                    }
                    intermediate[y * size + x] = cast(s16, Math.clamp((sum + 64) >> 7, -32768, 32767))
                }
            }

            for y in size
            {
                for x in size
                {
                    var sum = 0_s32
                    for k in size
                    {
                        sum += cast(s32, intermediate[y * size + k]) * cast(s32, Hevc.TransMatrix32[k * basis, x])
                    }
                    Swag.require(decoder.residual[y * size + x] == (sum + rounding) >> shift)
                }
            }
        }
    }
}
