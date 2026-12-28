using Core, Core.Math

// Bake a small depth mesh as ordinary geometry so the camera and every shadow pass use the same wind.
internal struct ImpostorRelief
{
    positions: Array!{Vector3}
    normals:   Array!{Vector3}
    tangents:  Array!{Vector4}
    uv:        Array!{Vector2}
    indices:   Array!{u16}
}

internal func bakeRelitImpostor(renderer: *Renderer, world: *const RenderWorld, path: string, layout: ImpostorLayout, bounds: Bounds, size: u32, wind: MeshWind) fail
{
    let radius      = bounds.radius()
    var colorAtlas  = ImpostorAtlas.create(size, layout.count())
    var normalAtlas = ImpostorAtlas.create(size, layout.count())
    var writer: ImpostorWriter
    for view in layout.count()
    {
        var camera = layout.camera(cast(u32, view))
        camera.sceneRadius = radius
        camera.distance    = radius * 3
        camera.halfHeight  = radius * (1 + 4 / cast(f32, size))
        let pixels  = try renderer.captureImpostorPixels(world, camera, size)
        var capture = ImpostorSurface.read(pixels.toSlice(), camera, size)
        let region  = impostorRegion(ref capture.color)
        capture.color.crop(region.left, cast(s32, size) - region.top, region.right - region.left, region.top - region.bottom)
        capture.normal.crop(region.left, cast(s32, size) - region.top, region.right - region.left, region.top - region.bottom)
        padImpostorColor(ref capture.color)
        padImpostorColor(ref capture.normal)
        let uv = colorAtlas.place(cast(u32, view), ref capture.color)
        discard normalAtlas.place(cast(u32, view), ref capture.normal)
        var relief = capture.relief(camera, region, uv)
        if wind.branchBend or wind.leafFlutter
        {
            // Unindexed vertices give all angles the same authored ground and crown for wind.
            for height in [bounds.min.y, bounds.max.y]
            {
                relief.positions.add({layout.center.x, height, layout.center.z})
                relief.normals.add(Vector3.UnitY)
                relief.tangents.add({1, 0, 0, 1})
                relief.uv.add(uv[0])
            }
        }

        writer.addRelief(ref relief)
    }

    let color  = colorAtlas.encode()
    let normal = normalAtlas.encode()
    try writer.saveRelief(path, layout, color.toSlice(), normal.toSlice(), wind)
}

private struct ImpostorSurface
{
    color:   Pixel.Image
    normal:  Pixel.Image
    depths:  Array!{f32}
    covered: Array!{bool}
    size:    s32
    depthMin, depthMax: f32
}

impl ImpostorSurface
{
    func read(bytes: [..] const u8, camera: OrbitCamera, size: u32)->ImpostorSurface
    {
        let width  = cast(s32, size)
        var result = ImpostorSurface{color: Pixel.Image.create(width, width, .RGBA8),
                                     normal: Pixel.Image.create(width, width, .RGBA8),
                                     size: width, depthMin: Swag.F32.Max, depthMax: -Swag.F32.Max}
        result.color.pixels.fill(0)
        result.normal.pixels.fill(0)
        result.depths.resize(size * size)
        result.covered.resize(size * size)
        if not bytes.count
        {
            return result
        }

        let texels  = cast([*] const f32, bytes.buffer)
        let inverse = camera.viewMatrix().multiplied(camera.projectionMatrix(1)).inverted()
        let axes    = camera.axes()
        for index in size * size
        {
            let at = index * 4
            if texels[at + 3] < 1
            {
                continue
            }

            let packed = cast(u32, texels[at + 3]) - 1
            for channel in 3
            {
                result.color.pixels[at + channel] = cast(u8, (packed >> (channel * 8)) & 255)
            }

            result.color.pixels[at + 3] = 255
            let normal = decodeNormal(texels[at + 1], texels[at + 2])
            result.normal.pixels[at]     = encodeNormal(normal.dot(axes.right))
            result.normal.pixels[at + 1] = encodeNormal(-normal.dot(axes.up))
            result.normal.pixels[at + 2] = encodeNormal(normal.dot(axes.back))
            result.normal.pixels[at + 3] = 255

            // In an orthographic view the offset along the viewing axis depends only on depth.
            let place = inverse.transformPoint({0, 0, texels[at] * 2 - 1})
            let depth = (place - camera.target).dot(axes.back)
            result.covered[index] = true
            result.depths[index]  = depth
            result.depthMin       = Math.min(result.depthMin, depth)
            result.depthMax       = Math.max(result.depthMax, depth)
        }

        return result
    }

    // Use two triangles on planar views. A bounded grid carries depth across the silhouette.
    mtd const relief(camera: OrbitCamera, region: ImpostorRegion, atlas: [4] Vector2)->ImpostorRelief
    {
        let hasDepth = .depthMin <= .depthMax
        let steps    = hasDepth and .depthMax - .depthMin > camera.sceneRadius * 0.02 ? 4_u32 : 1_u32
        let mean     = hasDepth ? (.depthMin + .depthMax) * 0.5 : 0
        let axes     = camera.axes()
        let extent   = camera.halfHeight
        let stride   = steps + 1
        let radius   = Math.max(region.right - region.left, region.top - region.bottom) / cast(s32, steps * 2) + 1
        var result: ImpostorRelief
        for y in stride
        {
            for x in stride
            {
                let u        = cast(f32, x) / steps
                let v        = cast(f32, y) / steps
                let px       = Math.lerp(cast(f32, region.left), cast(f32, region.right), u)
                let py       = Math.lerp(cast(f32, region.bottom), cast(f32, region.top), v)
                let depth    = steps > 1 ? .sampleDepth(px, py, radius, mean) : mean
                let position = camera.target + axes.right * ((2 * px / .size - 1) * extent) +
                               axes.up * ((2 * py / .size - 1) * extent) + axes.back * depth
                result.positions.add(position)
                result.normals.add(axes.back)
                result.tangents.add({axes.right.x, axes.right.y, axes.right.z, -1})
                result.uv.add({Math.lerp(atlas[0].x, atlas[1].x, u), Math.lerp(atlas[0].y, atlas[3].y, v)})
            }
        }

        for y in steps
        {
            for x in steps
            {
                let corner = cast(u16, y * stride + x)
                let above  = corner + cast(u16, stride)
                result.indices.add([corner, corner + 1, above + 1, corner, above + 1, above])
            }
        }

        return result
    }

    private mtd const sampleDepth(px, py: f32, radius: s32, fallback: f32)->f32
    {
        let centerX = cast(s32, px)
        let centerY = cast(s32, py)
        let range   = .depthMax - .depthMin
        var samples: u32
        var weight, sum, cross: f32
        var center, squared, depthProduct: Vector2
        for y in Math.max(0, centerY - radius) until Math.min(.size, centerY + radius + 1)
        {
            for x in Math.max(0, centerX - radius) until Math.min(.size, centerX + radius + 1)
            {
                let index = y * .size + x
                if .covered[index]
                {
                    let offset = Vector2{cast(f32, x) + 0.5 - px, cast(f32, y) + 0.5 - py}
                    let tap    = 1 / (1 + offset.dot(offset))
                    let depth  = (.depths[index] - fallback) / range
                    samples      += 1
                    weight       += tap
                    sum          += depth * tap
                    center       += offset * tap
                    squared      += Vector2{offset.x * offset.x, offset.y * offset.y} * tap
                    cross        += offset.x * offset.y * tap
                    depthProduct += offset * (depth * tap)
                }
            }
        }

        if weight == 0
        {
            return fallback
        }

        let offset   = center / weight
        var depth    = sum / weight
        let variance = squared / weight - Vector2{offset.x * offset.x, offset.y * offset.y}
        let xy       = cross / weight - offset.x * offset.y
        let det      = variance.x * variance.y - xy * xy
        let trace    = variance.x + variance.y
        // Evaluate the plane at the vertex so an edge that only covers one side does not
        // pull its depth toward the center of the covered pixels.
        if samples >= 3 and det > 1e-4 * trace * trace
        {
            let cov   = depthProduct / weight - offset * depth
            let slope = Vector2{cov.x * variance.y - cov.y * xy, cov.y * variance.x - cov.x * xy} / det
            depth -= slope.dot(offset)
        }

        return Math.clamp(fallback + depth * range, .depthMin, .depthMax)
    }
}

private func encodeNormal(value: f32)->u8
    => cast(u8, Math.clamp(value * 0.5 + 0.5, 0, 1) * 255 + 0.5)

private func decodeNormal(x, y: f32)->Vector3
{
    let sx   = x * 2 - 1
    let sy   = y * 2 - 1
    let z    = 1 - Math.abs(sx) - Math.abs(sy)
    let fold = Math.max(-z, 0)
    return (Vector3{sx + (sx >= 0 ? -fold : fold), sy + (sy >= 0 ? -fold : fold), z}).normalized()
}
