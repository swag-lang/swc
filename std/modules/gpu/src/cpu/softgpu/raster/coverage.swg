#global #[Swag.StrictSafety]
#global internal
#global namespace SoftGpu

using Core, Core.Math

impl Rasterizer
{
    // Derives the incremental form of the edge functions: `edge(x, y) = origin + stepX * x + stepY * y`.
    //
    // Everything is integer arithmetic, so a value reached by additions equals the direct evaluation.
    mtd setupEdges()
    {
        let t = ref .tri
        var k = 0
        while k < 3
        {
            let sx = -t.ey[k]
            let sy = t.ex[k]
            t.stepX[k]  = sx
            t.stepY[k]  = sy
            t.origin[k] = t.ey[k] * t.ax[k] - t.ex[k] * t.ay[k]
            let wide = sx * 512
            let high = sy * 512
            t.quadMin[k] = (wide < 0 ? wide : 0) + (high < 0 ? high : 0)
            t.quadMax[k] = (wide > 0 ? wide : 0) + (high > 0 ? high : 0)
            let rowStep = sy * 256
            let colStep = sx * 256
            let center  = (sx + sy) * 128
            var lanes: [4] s64
            var lane    = 0
            while lane < 4
            {
                let off = ((lane & 1) != 0 ? colStep : 0) + ((lane >> 1) != 0 ? rowStep : 0)
                lanes[lane] = off
                t.centerOff[k][lane] = off + center
                lane        += 1
            }

            var s = 0_u32
            while s < .samples
            {
                let inPixel = sx * .sampleX[s] + sy * .sampleY[s]
                lane = 0
                while lane < 4
                {
                    t.sampleOff[k][lane * 8 + s] = lanes[lane] + inPixel
                    lane += 1
                }

                s += 1
            }

            k += 1
        }
    }

    // Returns the value of edge `k` at the fixed point position (`x`, `y`).
    #[Swag.Inline]
    mtd const edge(k: u32, x, y: s64)->s64 => .tri.origin[k] + .tri.stepX[k] * x + .tri.stepY[k] * y

    // Tests the four pixel centers together. A negative edge value excludes its lane;
    // OR combines the sign bits of all three edges before extracting the mask.
    #[Swag.Inline]
    mtd const centerCoverage()->u32
    {
        let t       = ref .tri
        let e0      = Slice.loadAt!{Math.Simd.S64x4}(t.centerOff[0]) + Math.Simd.splatWide(.quadEdge[0] - t.bias[0])
        let e1      = Slice.loadAt!{Math.Simd.S64x4}(t.centerOff[1]) + Math.Simd.splatWide(.quadEdge[1] - t.bias[1])
        let e2      = Slice.loadAt!{Math.Simd.S64x4}(t.centerOff[2]) + Math.Simd.splatWide(.quadEdge[2] - t.bias[2])
        let outside = cast #bit(Math.Simd.U64x4, e0 | e1 | e2)
        return (~Math.Simd.bitmask(outside)) & 15
    }

    // Returns the coverage mask of every lane of the quad whose top left pixel is (`qx`, `qy`) and
    // whose edge values at that pixel corner are in `quadEdge`; the result is the union of the masks.
    //
    // A quad that lies entirely outside one edge covers nothing and one entirely inside all three
    // edges, the window and the viewport is fully covered; only the others test their samples.
    mtd quadCoverage(qx, qy: s64, coverage: [..] u32)->u32
    {
        let t  = ref .tri
        let e0 = .quadEdge[0]
        let e1 = .quadEdge[1]
        let e2 = .quadEdge[2]
        if e0 + t.quadMax[0] < t.bias[0] or
           e1 + t.quadMax[1] < t.bias[1] or
           e2 + t.quadMax[2] < t.bias[2]
        {
            coverage[0], coverage[1], coverage[2], coverage[3] = 0
            return 0
        }

        let x0 = qx << 8
        let y0 = qy << 8
        if e0 + t.quadMin[0] >= t.bias[0] and
           e1 + t.quadMin[1] >= t.bias[1] and
           e2 + t.quadMin[2] >= t.bias[2] and
           qx >= .winMinX and
           qx + 1 <= .winMaxX and
           qy >= .winMinY and
           qy + 1 <= .winMaxY and
           x0 >= .vpMinX and
           x0 + 512 <= .vpMaxX and
           y0 >= .vpMinY and
           y0 + 512 <= .vpMaxY
        {
            coverage[0], coverage[1], coverage[2], coverage[3] = .fullMask
            return .fullMask
        }

        // The single-sample position is the center. Clipped quads still need the
        // per-sample viewport and scissor checks below.
        if .samples == 1 and
           qx >= .winMinX and
           qx + 1 <= .winMaxX and
           qy >= .winMinY and
           qy + 1 <= .winMaxY and
           x0 >= .vpMinX and
           x0 + 512 <= .vpMaxX and
           y0 >= .vpMinY and
           y0 + 512 <= .vpMaxY
        {
            let mask = .centerCoverage()
            coverage[0] = mask & 1
            coverage[1] = (mask >> 1) & 1
            coverage[2] = (mask >> 2) & 1
            coverage[3] = (mask >> 3) & 1
            return mask
        }

        var anyMask = 0_u32
        var lane    = 0
        while lane < 4
        {
            let px   = qx + (lane & 1)
            let py   = qy + (lane >> 1)
            var mask = 0_u32
            if px >= .winMinX and px <= .winMaxX and py >= .winMinY and py <= .winMaxY
            {
                var s = 0_u32
                while s < .samples
                {
                    let sx = (px << 8) + .sampleX[s]
                    let sy = (py << 8) + .sampleY[s]
                    let at = lane * 8 + s
                    if sx >= .vpMinX and
                       sx < .vpMaxX and
                       sy >= .vpMinY and
                       sy < .vpMaxY and
                       e0 + t.sampleOff[0][at] >= t.bias[0] and
                       e1 + t.sampleOff[1][at] >= t.bias[1] and
                       e2 + t.sampleOff[2][at] >= t.bias[2]
                    {
                        mask |= 1_u32 << s
                    }

                    s += 1
                }
            }

            coverage[lane] = mask
            anyMask        |= mask
            lane           += 1
        }

        return anyMask
    }

    // Returns whether no sample of the 16 by 16 block at (`bx`, `by`) can be inside edge `k`.
    mtd blockOutside(bx, by: s64)->bool
    {
        let x0 = bx << 8
        let y0 = by << 8
        let x1 = (bx + 16) << 8
        let y1 = (by + 16) << 8
        for k in 3
        {
            // The corner that maximizes the edge function decides.
            let x = .tri.ey[k] > 0 ? x0 : x1
            let y = .tri.ex[k] > 0 ? y1 : y0
            if .edge(cast(u32, k), x, y) < .tri.bias[k]
            {
                return true
            }
        }

        return false
    }
}
