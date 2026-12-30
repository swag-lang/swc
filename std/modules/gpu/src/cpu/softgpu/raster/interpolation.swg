#global #[Swag.StrictSafety]
#global internal
#global namespace SoftGpu

using Core, Core.Math

// Interpolation weights and derived values at one window position.
struct Weights
{
    b1, b2: f32     // Screen space weights of vertices 1 and 2.
    p1, p2: f32     // Perspective-correct weights of vertices 1 and 2.
    invW:   f32     // Interpolated `1 / w`.
    depth:  f32     // Window depth with bias.
}

impl Rasterizer
{
    // Returns the depth bias of a triangle with window depths `z0`, `z1` and `z2`.
    //
    // The bias is `slope * depthBiasSlope + r * depthBias`, where `slope` is the larger depth
    // change per pixel along x or y and `r` the smallest step of a 32-bit float at the largest depth
    // of the triangle, `2^(exponent - 23)`. A non-zero `depthBiasClamp` limits its magnitude.
    mtd depthBiasFor(z0, z1, z2: f32)->f32
    {
        let state = ref .state
        if state.depthBias == 0 and state.depthBiasSlope == 0
        {
            return 0
        }

        let t     = ref .tri
        var slope = 0.0
        if state.depthBiasSlope != 0
        {
            let scale = 256.0 / t.rawF
            let dx    = Math.mulAdd(t.dz1, cast(f32, -t.ey[1]), t.dz2 * cast(f32, -t.ey[2])) * scale
            let dy    = Math.mulAdd(t.dz1, cast(f32, t.ex[1]), t.dz2 * cast(f32, t.ex[2])) * scale
            let ax    = dx < 0 ? -dx : dx
            let ay    = dy < 0 ? -dy : dy
            slope = ax > ay ? ax : ay
        }

        var largest = z0 < 0 ? -z0 : z0
        let a1      = z1 < 0 ? -z1 : z1
        let a2      = z2 < 0 ? -z2 : z2
        largest = a1 > largest ? a1 : largest
        largest = a2 > largest ? a2 : largest
        let exponent = cast(s32, (floatBits(largest) >> 23) & 0xFF)
        var unit     = 1.0e-45_f32
        if exponent - 23 >= 1
        {
            unit = bitsFloat(cast(u32, exponent - 23) << 23)
        }
        else
        {
            unit = bitsFloat(1)
        }

        var bias = Math.mulAdd(slope, state.depthBiasSlope, unit * state.depthBias)
        if state.depthBiasClamp != 0
        {
            let limit = state.depthBiasClamp < 0 ? -state.depthBiasClamp : state.depthBiasClamp
            bias = bias > limit ? limit : (bias < -limit ? -limit : bias)
        }

        return bias
    }

    // Returns the interpolation weights and the depth for the edge values `e0`, `e1` and `e2`.
    mtd weights(e0, e1, e2: s64)->Weights
    {
        let t  = ref .tri
        let b0 = cast(f32, e0) / t.rawF
        let b1 = cast(f32, e1) / t.rawF
        let b2 = cast(f32, e2) / t.rawF

        var w: Weights
        w.b1 = b1
        w.b2 = b2
        let n1 = b1 * t.invW[1]
        let n2 = b2 * t.invW[2]
        w.invW = Math.mulAdd(b2, t.invW[2], Math.mulAdd(b0, t.invW[0], n1))
        if w.invW > 0
        {
            w.p1 = n1 / w.invW
            w.p2 = n2 / w.invW
        }
        else
        {
            w.p1 = b1
            w.p2 = b2
        }

        w.depth = .depthFrom(b1, b2)
        return w
    }

    // Returns the weights of `lane` of the current quad at sample `at`, or at the pixel center when `at` is negative.
    mtd weightsAt(lane: u32, at: s32)->Weights
    {
        let t = ref .tri
        if at < 0
        {
            return .weights(.quadEdge[0] + t.centerOff[0][lane], .quadEdge[1] + t.centerOff[1][lane], .quadEdge[2] + t.centerOff[2][lane])
        }

        let index = lane * 8 + cast(u32, at)
        return .weights(.quadEdge[0] + t.sampleOff[0][index], .quadEdge[1] + t.sampleOff[1][index], .quadEdge[2] + t.sampleOff[2][index])
    }

    // Returns the weights of `lane` of the current quad at (`x`, `y`) pixels from the center of its pixel, rounded to
    // the grid of the rasterizer. An offset that is not a number, or is far from the pixel, stays close to it.
    mtd weightsOff(lane: u32, x, y: f32)->Weights
    {
        const Limit = 16.0_f32
        let px = (cast(s64, lane & 1) << 8) + 128 + (isFinite(x) ? toFixed(Math.clamp(x, -Limit, Limit)) : 0)
        let py = (cast(s64, lane >> 1) << 8) + 128 + (isFinite(y) ? toFixed(Math.clamp(y, -Limit, Limit)) : 0)
        let t  = ref .tri
        return .weights(.quadEdge[0] + t.stepX[0] * px + t.stepY[0] * py,
                        .quadEdge[1] + t.stepX[1] * px + t.stepY[1] * py,
                        .quadEdge[2] + t.stepX[2] * px + t.stepY[2] * py)
    }

    // Returns the varying at `location` for the weights of a position, following its qualifiers.
    #[Swag.Inline]
    mtd varying(location: u32, weights: Weights)->Math.Vector4
    {
        let t   = ref .tri
        let bit = 1_u32 << location
        if .state.flatMask & bit
        {
            return t.flat[location]
        }

        let linear = (.state.noPerspectiveMask & bit) != 0
        let w1     = linear ? weights.b1 : weights.p1
        let w2     = linear ? weights.b2 : weights.p2

        // The four components advance together in the same operation order as the scalar form.
        let a = Slice.loadAt!{Math.Simd.F32x4}(t.base, location)
        let d = Slice.loadAt!{Math.Simd.F32x4}(t.delta1, location)
        let e = Slice.loadAt!{Math.Simd.F32x4}(t.delta2, location)
        let lanes = Math.mulAdd(Math.Simd.splat(w2), e, Math.mulAdd(Math.Simd.splat(w1), d, a))
        return Slice.loadAt!{Math.Vector4}(Slice.ofValue(ref lanes))
    }

    // Returns the window depth, with bias, for the screen space weights `b1` and `b2`.
    mtd depthFrom(b1, b2: f32)->f32
    {
        var depth = Math.mulAdd(b2, .tri.dz2, Math.mulAdd(b1, .tri.dz1, .tri.z0)) + .tri.depthBias
        if .state.depthClamp
        {
            let low  = .minDepth < .maxDepth ? .minDepth : .maxDepth
            let high = .minDepth < .maxDepth ? .maxDepth : .minDepth
            depth = depth < low ? low : (depth > high ? high : depth)
        }

        return depth
    }

    // Returns the window depth of the sample `sample` of `lane` in the current quad.
    mtd depthAt(lane, sample: u32)->f32
    {
        let at = lane * 8 + sample
        let b1 = cast(f32, .quadEdge[1] + .tri.sampleOff[1][at]) / .tri.rawF
        let b2 = cast(f32, .quadEdge[2] + .tri.sampleOff[2][at]) / .tri.rawF
        return .depthFrom(b1, b2)
    }

    // Interpolates the varyings of `lane` at (`x`, `y`) and at the centroid position (`cx`, `cy`).
    //
    // `index` is the lane's place in the quad; `at` and `centroidAt` select the sample offsets of
    // the two positions, with `-1` standing for the pixel center.
    mtd interpolate(lane: *FragmentLane, index: u32, x, y, cx, cy: s64, at, centroidAt: s32)
    {
        let w = .weightsAt(index, at)
        lane.fragCoord.x = cast(f32, x) * (1.0 / 256.0)
        lane.fragCoord.y = cast(f32, y) * (1.0 / 256.0)
        lane.fragCoord.z = w.depth
        lane.fragCoord.w = w.invW

        var centroid = w
        let moved    = cx != x or cy != y
        if moved and .state.centroidMask
        {
            centroid = .weightsAt(index, centroidAt)
        }

        for i in .state.varyingCount
        {
            lane.varyings[i] = .varying(i, (.state.centroidMask & (1_u32 << i)) ? centroid : w)
        }
    }
}
