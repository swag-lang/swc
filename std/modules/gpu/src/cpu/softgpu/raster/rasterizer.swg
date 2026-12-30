#global internal
#global namespace SoftGpu

using Core, Core.Math

// A vertex after the viewport transform.
struct WindowVertex
{
    x, y:   s64     // Window position in 24.8 fixed point.
    z:      f32     // Window depth.
    invW:   f32     // One over the clip space `w`.
    source: maybe *const VertexOutput     // Vertex whose varyings this one carries.
}

// A triangle ready to rasterize: edge equations in integer arithmetic, plane equations in float.
//
// Vertices are ordered so that the 2D cross product `raw` is positive, which makes every edge
// function positive inside. Edge `k` runs from vertex `(k + 1) % 3` to vertex `(k + 2) % 3`, so
// it is opposite vertex `k` and its normalized value is the barycentric weight of that vertex.
struct TriangleSetup
{
    ax, ay:       [3] s64                               // Start of each edge.
    ex, ey:       [3] s64                               // Delta of each edge.
    bias:         [3] s64                               // Smallest accepted edge value: zero on a top or left edge, one elsewhere.
    stepX, stepY: [3] s64                               // Change of each edge function per pixel along x and y, in fixed point.
    origin:       [3] s64                               // Value of each edge function at the window origin.
    quadMin:      [3] s64                               // Smallest change of each edge function inside a 2x2 pixel quad.
    quadMax:      [3] s64                               // Largest change of each edge function inside a 2x2 pixel quad.
    centerOff:    [3] [4] s64                           // Change of each edge function from the quad corner to a lane's pixel center.
    sampleOff:    [3] [32] s64                          // Change of each edge function from the quad corner to a sample, by `lane * 8 + sample`.
    raw:          s64                                   // Twice the signed area, in fixed point squared.
    rawF:         f32                                   // `raw` as float.
    invW:         [3] f32                               // One over `w` per vertex.
    z0, dz1, dz2: f32                                   // Depth plane: `z0 + b1 * dz1 + b2 * dz2`.
    depthBias:    f32                                   // Added to every depth of the triangle.
    base:         [Raster.MaxVaryings] Math.Vector4     // Varying values at vertex 0.
    delta1:       [Raster.MaxVaryings] Math.Vector4     // Vertex 1 minus vertex 0.
    delta2:       [Raster.MaxVaryings] Math.Vector4     // Vertex 2 minus vertex 0.
    flat:         [Raster.MaxVaryings] Math.Vector4     // Values of the provoking vertex.
    frontFacing:  bool
    minX, minY, maxX, maxY: s64     // Pixel bounding box, inclusive.
}

// Turns assembled primitives into fragment quads and merges the shaded results.
struct Rasterizer
{
    state:                              RasterState
    merger:                             Merger
    runner:                             maybe IFragmentRunner
    clipper:                            Clipper
    width:                              u32
    height:                             u32
    samples:                            u32
    fullMask:                           u32
    sampleX:                            [8] s64
    sampleY:                            [8] s64
    vpX, vpY, vpW, vpH:                 f32
    minDepth, maxDepth:                 f32
    vpMinX, vpMinY, vpMaxX, vpMaxY:     s64
    winMinX, winMinY, winMaxX, winMaxY: s64
    earlyTests:                         bool
    primitiveId:                        u32
    tri:                                TriangleSetup
    quad:                               FragmentQuad
    result:                             FragmentResult
    clip:                               ClipPolygon
    scratch:                            ClipPolygon
    window:                             [ClipVertexCapacity] WindowVertex
    corners:                            [4] WindowVertex
    cornerSource:                       [2] VertexOutput
    depths:                             [4] [8] f32
    quadEdge:                           [3] s64     // Edge functions at the top left corner of the current quad.
    centroids:                          [4] u32     // Sample at which each lane of the quad evaluates its centroid, `NoSample` for the center of the pixel.
}

impl Rasterizer
{
    // Prepares the rasterizer for a draw over `attachments`.
    mtd begin(state: *const RasterState, attachments: *const Attachments, runner: IFragmentRunner) fail
        where .merger.depth keeps attachments.depth
        where .merger.colors keeps attachments.colors
        where .runner keeps runner
    {
        .state  = deref state
        .runner = runner
        .merger.bind(state, attachments.colorCount, attachments.depth)
        for i in attachments.colorCount
        {
            .merger.bindColor(i, unwrap attachments.colors[i], state)
        }

        var width  = 0_u32
        var height = 0_u32
        if attachments.colorCount
        {
            let first = unwrap attachments.colors[0]
            width  = first.width()
            height = first.height()
        }
        else if attachments.depth != null
        {
            let depth = attachments.depth
            width  = depth.width()
            height = depth.height()
        }
        else
        {
            fail Errors.BadParameterError{"a draw needs at least one attachment"}
        }

        let samples = state.samples
        if samples != 1 and samples != 2 and samples != 4 and samples != 8
        {
            fail Errors.BadParameterError{"the sample count of a draw is 1, 2, 4 or 8"}
        }

        for i in attachments.colorCount
        {
            let color = unwrap attachments.colors[i]
            if color.width() != width or color.height() != height or color.samples() != samples
            {
                fail Errors.BadParameterError{"a color attachment differs in size or samples from the draw"}
            }
        }

        if attachments.depth != null
        {
            let depth = attachments.depth
            if depth.width() != width or depth.height() != height or depth.samples() != samples
            {
                fail Errors.BadParameterError{"the depth attachment differs in size or samples from the draw"}
            }
        }

        if state.varyingCount > Raster.MaxVaryings
        {
            fail Errors.BadParameterError{"a draw reads more varyings than SoftGpu carries"}
        }

        .width    = width
        .height   = height
        .samples  = samples
        .fullMask = (1_u32 << samples) - 1

        .quad.rasterizer = me
        .setSamplePositions()
        .setWindow()

        .clipper.negativeOneToOne = state.clipDepth == .NegativeOneToOne
        .clipper.clampDepth       = state.depthClamp
        .clipper.varyingCount     = state.varyingCount
        let guardX = 2.0 * GuardBandPixels / .vpW
        let guardY = 2.0 * GuardBandPixels / .vpH
        .clipper.guardX = guardX > 1 ? guardX : 1
        .clipper.guardY = guardY > 1 ? guardY : 1

        let forced = state.earlyFragmentTests and not state.shaderWritesDepth
        let auto   = not state.shaderWritesDepth and not state.shaderMayDiscard and not state.alphaToCoverage
        .earlyTests = .merger.testsDepthOrStencil() and (forced or auto)
    }

    // Fills the sample position tables, in 1/256 pixel, from the standard Vulkan locations.
    mtd setSamplePositions()
    {
        switch .samples
        {
        case 1:
            .sampleX[0], .sampleY[0] = 128

        case 2:
            .sampleX[0] = 192
            .sampleY[0] = 192
            .sampleX[1] = 64
            .sampleY[1] = 64

        case 4:
            .sampleX[0] = 96
            .sampleY[0] = 32
            .sampleX[1] = 224
            .sampleY[1] = 96
            .sampleX[2] = 32
            .sampleY[2] = 160
            .sampleX[3] = 160
            .sampleY[3] = 224

        default:
            .sampleX = [144, 112, 208, 80, 48, 16, 176, 240]
            .sampleY = [80, 176, 144, 48, 208, 112, 240, 16]
        }
    }

    // Resolves the viewport and the scissor into the window rectangles used by the traversal.
    mtd setWindow()
    {
        let state = ref .state
        .vpX, .vpY, .minDepth = 0
        .maxDepth = 1
        .vpW      = cast(f32, .width)
        .vpH      = cast(f32, .height)
        if state.viewport.width > 0 and state.viewport.height > 0
        {
            .vpX      = state.viewport.x
            .vpY      = state.viewport.y
            .vpW      = state.viewport.width
            .vpH      = state.viewport.height
            .minDepth = state.viewport.minDepth
            .maxDepth = state.viewport.maxDepth
        }

        .vpMinX = toFixed(.vpX)
        .vpMinY = toFixed(.vpY)
        .vpMaxX = toFixed(.vpX + .vpW)
        .vpMaxY = toFixed(.vpY + .vpH)

        // Pixels whose samples can fall inside the viewport, the scissor and the attachment.
        var minX = .vpMinX >> 8
        var minY = .vpMinY >> 8
        var maxX = (.vpMaxX + 255) >> 8
        var maxY = (.vpMaxY + 255) >> 8
        maxX -= 1
        maxY -= 1
        if state.scissorEnable
        {
            let sx = cast(s64, state.scissor.x)
            let sy = cast(s64, state.scissor.y)
            minX = minX > sx ? minX : sx
            minY = minY > sy ? minY : sy
            let right  = sx + cast(s64, state.scissor.width) - 1
            let bottom = sy + cast(s64, state.scissor.height) - 1
            maxX = maxX < right ? maxX : right
            maxY = maxY < bottom ? maxY : bottom
        }

        minX = minX > 0 ? minX : 0
        minY = minY > 0 ? minY : 0
        let lastX = cast(s64, .width) - 1
        let lastY = cast(s64, .height) - 1
        .winMinX = minX
        .winMinY = minY
        .winMaxX = maxX < lastX ? maxX : lastX
        .winMaxY = maxY < lastY ? maxY : lastY
    }

    // Converts a clip space vertex to window space; returns false when its position is not finite.
    mtd toWindow(vertex: *const VertexOutput, result: *WindowVertex)->bool
        where result.source keeps vertex
    {
        let invW = 1.0 / vertex.position.w
        let ndcX = vertex.position.x * invW
        let ndcY = vertex.position.y * invW
        let ndcZ = vertex.position.z * invW
        let winX = Math.mulAdd(ndcX * 0.5 + 0.5, .vpW, .vpX)
        let winY = Math.mulAdd(ndcY * 0.5 + 0.5, .vpH, .vpY)
        var unit = ndcZ
        if .state.clipDepth == .NegativeOneToOne
        {
            unit = ndcZ * 0.5 + 0.5
        }

        var depth = Math.mulAdd(unit, .maxDepth - .minDepth, .minDepth)
        if .state.depthClamp
        {
            let low  = .minDepth < .maxDepth ? .minDepth : .maxDepth
            let high = .minDepth < .maxDepth ? .maxDepth : .minDepth
            depth = depth < low ? low : (depth > high ? high : depth)
        }

        // Reject what the fixed point cannot hold: a NaN, an infinity or a huge magnitude. The test
        // reads the exponent bits so that no floating-point assumption of the build can remove it.
        let limit = 1.0e6
        if not (isFinite(winX) and
                isFinite(winY) and
                isFinite(depth) and
                winX > -limit and
                winX < limit and
                winY > -limit and
                winY < limit)
        {
            return false
        }

        result.x      = toFixed(winX)
        result.y      = toFixed(winY)
        result.z      = depth
        result.invW   = invW
        result.source = vertex
        return true
    }

    // Draws the vertices as `topology` primitives; `indices` selects them when `indexed` is set.
    mtd run(vertices: [..] const VertexOutput, indices: [..] const u32, indexed: bool) fail
        where .corners keeps vertices
        where .window keeps vertices
    {
        let count   = indexed ? indices.count : vertices.count
        let restart = indexed and .state.primitiveRestart
        if indexed
        {
            for i in indices.count
            {
                let index = indices[i]
                if not (restart and index == Raster.RestartIndex) and index >= vertices.count
                {
                    fail Errors.BadParameterError{"an index passes the end of the vertices"}
                }
            }
        }

        // Runs of indices between restart values assemble independently.
        var start = 0_u64
        while start <= count
        {
            var stop = start
            while stop < count and not (restart and indices[stop] == Raster.RestartIndex)
            {
                stop += 1
            }

            .assemble(vertices, indices, indexed, start, stop)
            start = stop + 1
        }
    }

    // Returns the vertex at position `i` of the assembled sequence.
    mtd const fetch(vertices: [..] const VertexOutput, indices: [..] const u32, indexed: bool, i: u64)->*const VertexOutput
        where result from vertices
    {
        return indexed ? ref vertices[indices[i]] : ref vertices[i]
    }

    // Assembles the primitives of the run `start` to `stop` and draws them.
    mtd assemble(vertices: [..] const VertexOutput, indices: [..] const u32, indexed: bool, start, stop: u64)
        where .corners keeps vertices
        where .window keeps vertices
    {
        let count = stop - start
        switch .state.topology
        {
        case .TriangleList:
            var i = 0_u64
            while i + 3 <= count
            {
                let a = .fetch(vertices, indices, indexed, start + i)
                let b = .fetch(vertices, indices, indexed, start + i + 1)
                let c = .fetch(vertices, indices, indexed, start + i + 2)
                .triangle(a, b, c, a)
                .primitiveId += 1
                i += 3
            }

        case .TriangleStrip:
            var i = 0_u64
            while i + 3 <= count
            {
                let a = .fetch(vertices, indices, indexed, start + i)
                let b = .fetch(vertices, indices, indexed, start + i + 1)
                let c = .fetch(vertices, indices, indexed, start + i + 2)
                if i & 1
                {
                    .triangle(b, a, c, a)
                }
                else
                {
                    .triangle(a, b, c, a)
                }

                .primitiveId += 1
                i += 1
            }

        case .TriangleFan:
            var i = 1_u64
            while i + 2 <= count
            {
                let a = .fetch(vertices, indices, indexed, start)
                let b = .fetch(vertices, indices, indexed, start + i)
                let c = .fetch(vertices, indices, indexed, start + i + 1)
                .triangle(a, b, c, b)
                .primitiveId += 1
                i += 1
            }

        case .LineList:
            var i = 0_u64
            while i + 2 <= count
            {
                .line(.fetch(vertices, indices, indexed, start + i), .fetch(vertices, indices, indexed, start + i + 1))
                .primitiveId += 1
                i += 2
            }

        case .LineStrip:
            var i = 0_u64
            while i + 2 <= count
            {
                .line(.fetch(vertices, indices, indexed, start + i), .fetch(vertices, indices, indexed, start + i + 1))
                .primitiveId += 1
                i += 1
            }

        default:
            var i = 0_u64
            while i < count
            {
                .point(.fetch(vertices, indices, indexed, start + i))
                .primitiveId += 1
                i += 1
            }
        }
    }

    // Clips, culls and draws one triangle; `provoking` supplies the `flat` varyings.
    mtd triangle(a, b, c, provoking: *const VertexOutput)
        where .window keeps a
        where .window keeps b
        where .window keeps c
    {
        let codeA = .clipper.outcode(a.position)
        let codeB = .clipper.outcode(b.position)
        let codeC = .clipper.outcode(c.position)
        if codeA & codeB & codeC
        {
            return
        }

        var count   = 3_u32
        let outside = codeA | codeB | codeC
        if outside
        {
            .clip.vertices[0] = a
            .clip.vertices[1] = b
            .clip.vertices[2] = c
            .clip.count       = 3
            .clipper.clipPolygon(ref .clip, ref .scratch, outside)
            count = .clip.count
            if count < 3
            {
                return
            }

            for i in count
            {
                if not .toWindow(ref .clip.vertices[i], ref .window[i])
                {
                    return
                }
            }
        }
        else
        {
            if not .toWindow(a, ref .window[0]) or
               not .toWindow(b, ref .window[1]) or
               not .toWindow(c, ref .window[2])
            {
                return
            }
        }

        // The face is decided by the signed area of the whole clipped polygon.
        var area = 0_s64
        for i in count
        {
            let p = ref .window[i]
            let q = ref .window[(i + 1) % count]
            area += p.x * q.y - q.x * p.y
        }

        if area == 0
        {
            return
        }

        let front = (area < 0) == (.state.frontFace == .CounterClockwise)
        if (front and (.state.cullMode == .Front or .state.cullMode == .FrontAndBack)) or
           (not front and (.state.cullMode == .Back or .state.cullMode == .FrontAndBack))
        {
            return
        }

        for k in 1 until count - 1
        {
            .emit(ref .window[0], ref .window[k], ref .window[k + 1], front, provoking)
        }
    }

    // Draws a line as a rectangle of `lineWidth` pixels centered on the segment.
    mtd line(a, b: *const VertexOutput)
        where .corners keeps a
        where .corners keeps b
    {
        let codeA = .clipper.outcode(a.position)
        let codeB = .clipper.outcode(b.position)
        if codeA & codeB
        {
            return
        }

        var first   = a
        var second  = b
        let outside = codeA | codeB
        if outside
        {
            .clip.vertices[0] = a
            .clip.vertices[1] = b
            .clip.count       = 2

            // A segment clips like a degenerate polygon: the two edges are the segment twice.
            for plane in ClipPlaneCount
            {
                if not (outside & (1_u32 << plane))
                {
                    continue
                }

                let da = .clipper.distance(cast(u32, plane), .clip.vertices[0].position)
                let db = .clipper.distance(cast(u32, plane), .clip.vertices[1].position)
                if da >= 0 and db >= 0
                {
                    continue
                }

                if da < 0 and db < 0
                {
                    return
                }

                var cut: VertexOutput
                if da >= 0
                {
                    .clipper.interpolate(ref .clip.vertices[0], ref .clip.vertices[1], da / (da - db), ref cut)
                    .clip.vertices[1] = cut
                }
                else
                {
                    .clipper.interpolate(ref .clip.vertices[1], ref .clip.vertices[0], db / (db - da), ref cut)
                    .clip.vertices[0] = cut
                }
            }

            first  = ref .clip.vertices[0]
            second = ref .clip.vertices[1]
        }

        var wa, wb: WindowVertex
        if not .toWindow(first, ref wa) or not .toWindow(second, ref wb)
        {
            return
        }

        let x0     = cast(f32, wa.x) * (1.0 / 256.0)
        let y0     = cast(f32, wa.y) * (1.0 / 256.0)
        let x1     = cast(f32, wb.x) * (1.0 / 256.0)
        let y1     = cast(f32, wb.y) * (1.0 / 256.0)
        let dx     = x1 - x0
        let dy     = y1 - y0
        let length = Math.sqrt(Math.mulAdd(dx, dx, dy * dy))
        if not (length > 0)
        {
            return
        }

        let half = .state.lineWidth * 0.5
        let nx   = -dy / length * half
        let ny   = dx / length * half
        .corners[0]   = wa
        .corners[1]   = wa
        .corners[2]   = wb
        .corners[3]   = wb
        .corners[0].x = toFixed(x0 + nx)
        .corners[0].y = toFixed(y0 + ny)
        .corners[1].x = toFixed(x0 - nx)
        .corners[1].y = toFixed(y0 - ny)
        .corners[2].x = toFixed(x1 - nx)
        .corners[2].y = toFixed(y1 - ny)
        .corners[3].x = toFixed(x1 + nx)
        .corners[3].y = toFixed(y1 + ny)
        .emit(ref .corners[0], ref .corners[1], ref .corners[2], true, a)
        .emit(ref .corners[0], ref .corners[2], ref .corners[3], true, a)
    }

    // Draws a point as a square of the vertex's point size, centered on it.
    mtd point(a: *const VertexOutput)
    {
        if .clipper.outcode(a.position)
        {
            return
        }

        var wa: WindowVertex
        if not .toWindow(a, ref wa)
        {
            return
        }

        let half = a.pointSize * 0.5
        let x    = cast(f32, wa.x) * (1.0 / 256.0)
        let y    = cast(f32, wa.y) * (1.0 / 256.0)
        for i in 4
        {
            .corners[i] = wa
        }

        .corners[0].x = toFixed(x - half)

        .corners[0].y = toFixed(y - half)
        .corners[1].x = toFixed(x + half)
        .corners[1].y = toFixed(y - half)
        .corners[2].x = toFixed(x + half)
        .corners[2].y = toFixed(y + half)
        .corners[3].x = toFixed(x - half)
        .corners[3].y = toFixed(y + half)
        .emit(ref .corners[0], ref .corners[1], ref .corners[2], true, a)
        .emit(ref .corners[0], ref .corners[2], ref .corners[3], true, a)
    }
}

impl Rasterizer
{
    // Builds the setup of the triangle `a`, `b`, `c` and rasterizes it.
    //
    // Window vertices come in any winding; they are reordered so the area is positive.
    mtd emit(a, b, c: *const WindowVertex, front: bool, provoking: *const VertexOutput)
    {
        var v0  = a
        var v1  = b
        var v2  = c
        var raw = (v1.x - v0.x) * (v2.y - v0.y) - (v1.y - v0.y) * (v2.x - v0.x)
        if raw == 0
        {
            return
        }

        if raw < 0
        {
            let swap = v1
            v1  = v2
            v2  = swap
            raw = -raw
        }

        let t = ref .tri
        t.raw         = raw
        t.rawF        = cast(f32, raw)
        t.frontFacing = front
        let order: [3] *const WindowVertex = [v0, v1, v2]
        for k in 3
        {
            let tail = order[(k + 1) % 3]
            let head = order[(k + 2) % 3]
            t.ax[k] = tail.x
            t.ay[k] = tail.y
            t.ex[k] = head.x - tail.x
            t.ey[k] = head.y - tail.y
            let topLeft = (t.ey[k] == 0 and t.ex[k] > 0) or t.ey[k] < 0
            t.bias[k] = topLeft ? 0 : 1
            t.invW[k] = order[k].invW
        }

        .setupEdges()

        // Depth plane and the bias that follows the triangle's slope.
        t.z0        = v0.z
        t.dz1       = v1.z - v0.z
        t.dz2       = v2.z - v0.z
        t.depthBias = .depthBiasFor(order[0].z, order[1].z, order[2].z)

        let count = .state.varyingCount
        for i in count
        {
            let p0 = ref v0.source!.varyings[i]
            let p1 = ref v1.source!.varyings[i]
            let p2 = ref v2.source!.varyings[i]
            t.base[i]   = p0
            t.delta1[i] = Math.Vector4{p1.x - p0.x, p1.y - p0.y, p1.z - p0.z, p1.w - p0.w}
            t.delta2[i] = Math.Vector4{p2.x - p0.x, p2.y - p0.y, p2.z - p0.z, p2.w - p0.w}
            t.flat[i]   = provoking.varyings[i]
        }

        // Bounding box of the vertices, in pixels, clamped to the window.
        let minX = Math.min(v0.x, v1.x, v2.x) >> 8
        let minY = Math.min(v0.y, v1.y, v2.y) >> 8
        let maxX = Math.max(v0.x, v1.x, v2.x) >> 8
        let maxY = Math.max(v0.y, v1.y, v2.y) >> 8
        t.minX = Math.max(minX, .winMinX)
        t.minY = Math.max(minY, .winMinY)
        t.maxX = Math.min(maxX, .winMaxX)
        t.maxY = Math.min(maxY, .winMaxY)
        if t.minX > t.maxX or t.minY > t.maxY
        {
            return
        }

        .quad.layer         = provoking.layer
        .quad.viewportIndex = provoking.viewportIndex
        .rasterize()
    }

    // Visits the quads of the triangle's bounding box in raster order and processes covered ones.
    mtd rasterize()
    {
        let t      = ref .tri
        let firstX = t.minX & ~1_s64
        let firstY = t.minY & ~1_s64
        var by     = firstY & ~15_s64
        while by <= t.maxY
        {
            var bx = firstX & ~15_s64
            while bx <= t.maxX
            {
                if not .blockOutside(bx, by)
                {
                    var qy = by > firstY ? by : firstY
                    while qy < by + 16 and qy <= t.maxY
                    {
                        var qx = bx > firstX ? bx : firstX
                        let rx = qx << 8
                        let ry = qy << 8
                        .quadEdge[0] = t.origin[0] + t.stepX[0] * rx + t.stepY[0] * ry
                        .quadEdge[1] = t.origin[1] + t.stepX[1] * rx + t.stepY[1] * ry
                        .quadEdge[2] = t.origin[2] + t.stepX[2] * rx + t.stepY[2] * ry
                        while qx < bx + 16 and qx <= t.maxX
                        {
                            var coverage: [4] u32
                            if .quadCoverage(qx, qy, coverage)
                            {
                                .quadAt(qx, qy, coverage)
                            }

                            .quadEdge[0] += t.stepX[0] * 512
                            .quadEdge[1] += t.stepX[1] * 512
                            .quadEdge[2] += t.stepX[2] * 512
                            qx += 2
                        }

                        qy += 2
                    }
                }

                bx += 16
            }

            by += 16
        }
    }
}

impl Rasterizer
{
    // Returns the mask of samples that stay covered after alpha to coverage: the first
    // `round(alpha * samples)` samples, with halves rounded up.
    func alphaMask(alpha: f32, samples: u32)->u32
    {
        let count = cast(u32, Math.mulAdd(saturate(alpha), cast(f32, samples), 0.5))
        return count >= 32 ? 0xFFFFFFFF : (1_u32 << count) - 1
    }

    // Shades and merges the quad whose top left pixel is (`qx`, `qy`).
    //
    // `coverage` holds the covered samples of each lane. The depth and stencil tests of an early
    // draw run first and turn lanes that fail them into helpers; when no lane is left the quad is
    // skipped without shading.
    mtd quadAt(qx, qy: s64, coverage: [..] u32)
    {
        let needsDepth = .merger.hasDepth and .state.depthTest
        if needsDepth
        {
            for lane in 4
            {
                for s in .samples
                {
                    if coverage[lane] & (1_u32 << s)
                    {
                        .depths[lane][s] = .depthAt(cast(u32, lane), s)
                    }
                }
            }
        }

        if .earlyTests
        {
            var anyCovered = 0_u32
            for lane in 4
            {
                if coverage[lane]
                {
                    let px = cast(u32, qx + (lane & 1))
                    let py = cast(u32, qy + (lane >> 1))
                    coverage[lane] = .merger.testSamples(px, py, coverage[lane], .depths[lane], .tri.frontFacing)
                    anyCovered     |= coverage[lane]
                }
            }

            if not anyCovered
            {
                return
            }
        }

        .quad.x            = cast(u32, qx)
        .quad.y            = cast(u32, qy)
        .quad.primitiveId  = .primitiveId
        .quad.varyingCount = .state.varyingCount
        if .state.sampleShading and .samples > 1
        {
            for s in .samples
            {
                var mask: [4] u32
                var anyCovered = 0_u32
                for lane in 4
                {
                    mask[lane] = coverage[lane] & (1_u32 << s)
                    anyCovered |= mask[lane]
                }

                if anyCovered
                {
                    .quad.sampleId = s
                    .shadeQuad(qx, qy, mask, true, s)
                }
            }
        }
        else
        {
            .quad.sampleId = 0
            .shadeQuad(qx, qy, coverage, false, 0)
        }
    }

    // Runs the fragment shader for the quad with the lane masks `mask` and merges its output.
    //
    // With `perSample`, every lane is evaluated at the position of sample `sample`.
    mtd shadeQuad(qx, qy: s64, mask: [..] u32, perSample: bool, sample: u32)
    {
        for lane in 4
        {
            let px         = qx + (lane & 1)
            let py         = qy + (lane >> 1)
            var x          = (px << 8) + 128
            var y          = (py << 8) + 128
            var cx         = x
            var cy         = y
            var at         = -1_s32
            var centroidAt = -1_s32
            if perSample
            {
                x          = (px << 8) + .sampleX[sample]
                y          = (py << 8) + .sampleY[sample]
                cx         = x
                cy         = y
                at         = cast(s32, sample)
                centroidAt = at
            }
            else if mask[lane] and mask[lane] != .fullMask
            {
                // Centroid: the first covered sample, unless the whole pixel is covered.
                for s in .samples
                {
                    if mask[lane] & (1_u32 << s)
                    {
                        cx         = (px << 8) + .sampleX[s]
                        cy         = (py << 8) + .sampleY[s]
                        centroidAt = cast(s32, s)
                        break
                    }
                }
            }

            let l = ref .quad.lanes[lane]
            l.active         = mask[lane] != 0
            l.frontFacing    = .tri.frontFacing
            l.sampleMaskIn   = perSample ? (1_u32 << sample) : mask[lane]
            .centroids[lane] = centroidAt < 0 ? NoSample : cast(u32, centroidAt)
            .interpolate(l, cast(u32, lane), x, y, cx, cy, at, centroidAt)
        }

        .result = FragmentResult{}
        for lane in 4
        {
            .result.lanes[lane].sampleMask = 0xFFFFFFFF
        }

        .runner!.shade(ref .quad, ref .result)

        for lane in 4
        {
            if not mask[lane]
            {
                continue
            }

            let r = ref .result.lanes[lane]
            if r.discarded
            {
                continue
            }

            let px      = cast(u32, qx + (lane & 1))
            let py      = cast(u32, qy + (lane >> 1))
            var covered = mask[lane] & r.sampleMask
            if .state.alphaToCoverage and .samples > 1
            {
                covered &= alphaMask(r.colors[0].w, .samples)
            }

            if not .earlyTests and .merger.testsDepthOrStencil()
            {
                var depths: [8] f32
                if r.writesDepth
                {
                    var written = r.depth
                    if .state.depthClamp
                    {
                        let low  = .minDepth < .maxDepth ? .minDepth : .maxDepth
                        let high = .minDepth < .maxDepth ? .maxDepth : .minDepth
                        written = written < low ? low : (written > high ? high : written)
                    }

                    for s in 8
                    {
                        depths[s] = written
                    }
                }
                else
                {
                    depths = .depths[lane]
                }

                covered = .merger.testSamples(px, py, covered, depths, .tri.frontFacing)
            }

            .merger.writeColors(px, py, covered, r)
        }
    }
}
