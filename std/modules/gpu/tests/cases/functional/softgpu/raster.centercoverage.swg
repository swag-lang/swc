#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core

// The SIMD center test must agree with the signed edge rule for every combination
// of the three edge masks, including exact ties and values beyond 32 bits.
#test
{
    var raster: Rasterizer
    let scale = 1_s64 << 40
    for mask0 in 16
    {
        for mask1 in 16
        {
            for mask2 in 16
            {
                let masks = [mask0, mask1, mask2]
                for edge in 3
                {
                    raster.quadEdge[edge] = scale
                    raster.tri.bias[edge] = cast(s64, edge & 1)
                    for lane in 4
                    {
                        let inside = (masks[edge] & (1_u32 << lane)) != 0
                        let delta  = inside ? (lane % 2 == 0 ? 0_s64 : scale) : (lane % 2 == 0 ? -1_s64 : -scale)
                        raster.tri.centerOff[edge][lane] = -scale + raster.tri.bias[edge] + delta
                    }
                }

                Swag.require(raster.centerCoverage() == (mask0 & mask1 & mask2))
            }
        }
    }
}
