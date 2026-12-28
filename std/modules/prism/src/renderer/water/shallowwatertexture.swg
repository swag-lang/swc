#global public

using Core, Core.Math

// Borrows a simulated surface from a [[Prism.ShallowWaterTexture]] on the renderer's device.
//
// It refers to the texture's latest upload and expires when the owner is dropped. Use a
// zero value for a [[Prism.WaterSurface]] driven entirely by its analytic waves.
#[Swag.Opaque]
struct ShallowWaterFrame
{
    texture:            TextureHandle
    descriptor:         Descriptor
    velocity:           TextureHandle
    velocityDescriptor: Descriptor
    domain:             Vector4     // Minimum world XZ followed by reciprocal extent.
    cells:              Vector2     // Reciprocal grid dimensions.
    wetness:            SurfaceWetnessField
    elevationDatum:     f32               // World elevation represented by zero in both textures.
    elevationTexels:    [..] const u16 = [] // Borrows the fixed-size CPU upload buffer.
}

internal impl ShallowWaterFrame
{
    // Bounds bilinear heights over a small, fully simulated patch and checks whether
    // every contributing cell is dry. Leave the spectral blend and large patches to the GPU.
    mtd const elevationRange(center: Vector2, radius: f32)->struct {low, high: f32, known, dry: bool}
    {
        if not .elevationTexels.count
        {
            return {0, 0, false, false}
        }

        let scale = Vector2{.domain.z / .cells.x, .domain.w / .cells.y}
        let at    = (center - Vector2{.domain.x, .domain.y}) * scale
        let reach = scale * radius
        let lower = at - reach
        let upper = at + reach
        let size  = Vector2{Math.round(1 / .cells.x), Math.round(1 / .cells.y)}
        let border = Vector2{Math.max(scale.x * Shading.ShallowBlendWidth, 0.5),
                             Math.max(scale.y * Shading.ShallowBlendWidth, 0.5)}
        if lower.x < border.x or lower.y < border.y or upper.x > size.x - border.x or upper.y > size.y - border.y or
           reach.x > 5 or reach.y > 5
        {
            return {0, 0, false, false}
        }

        let x0    = cast(u64, Math.floor(lower.x - 0.5))
        let z0    = cast(u64, Math.floor(lower.y - 0.5))
        let x1    = cast(u64, Math.ceil(upper.x - 0.5))
        let z1    = cast(u64, Math.ceil(upper.y - 0.5))
        let width = cast(u64, size.x)
        var low   = Swag.F32.Max
        var high  = -Swag.F32.Max
        var dry   = true
        for z in z0 to z1
        {
            for x in x0 to x1
            {
                let texel  = (z * width + x) * 4
                let height = Gpu.halfToFloat(.elevationTexels[texel])
                dry  = dry and .elevationTexels[texel + 1] == 0
                low  = Math.min(low, height)
                high = Math.max(high, height)
            }
        }

        return {low + .elevationDatum, high + .elevationDatum, true, dry}
    }
}

// CPU durations and logical transfer size of [[Prism.ShallowWaterTexture.updateTimed]].
struct ShallowWaterTextureTiming
{
    public
    {
        interpolationUs: u64     // Time blending two solved states, in microseconds.
        stateUs:         u64     // Time packing elevation, wet depth, foam and velocity, in microseconds.
        curvatureUs:     u64     // Time computing and packing curvature, in microseconds.
        wetnessUs:       u64     // Time packing residual wetness, in microseconds.
        uploadUs:        u64     // CPU time inside device texture writes, in microseconds.
        uploadBytes:     u64     // Source bytes supplied to the device.
    }
}

// Owns textures for the elevation, wet depth, foam, velocity and optional retained wetness of a
// [[Prism.ShallowWater]] simulation. The device must outlive the texture.
#[Swag.Opaque, Swag.NoCopy]
struct ShallowWaterTexture
{
    device:   IDevice
    frame:    ShallowWaterFrame
    width:    u32
    height:   u32
    origin:   Vector2
    cellSize: f32
    texels:   Array!{u16}
    flow:     Array!{u16}
    wet:      Array!{u16}
    blended:  Array!{Vector4}
}

impl ShallowWaterTexture
{
    // Allocates a texture on the device and uploads the current simulation state.
    // Fails if the device cannot allocate or upload the texture.
    func create(device: IDevice, simulation: *const ShallowWater)->ShallowWaterTexture fail
    {
        let grid   = simulation.desc
        var result = ShallowWaterTexture{device: device}
        result.width    = grid.width
        result.height   = grid.height
        result.origin   = grid.origin
        result.cellSize             = grid.cellSize
        result.frame.elevationDatum = grid.level
        result.texels.resize(simulation.cells.count * 4)
        result.flow.resize(simulation.cells.count * 4)
        if simulation.wetness.count
        {
            result.wet.resize(simulation.wetness.count * 4)
            result.frame.wetness.elevation = grid.level
        }

        result.writeTexels(simulation, simulation.cells.toSlice())
        result.frame.texture            = try device.createTexture({grid.width, grid.height, format: .Rgba16Float, mipmaps: false}, bytes(result.texels.toSlice()))
        result.frame.descriptor         = try device.createTextureDescriptor(result.frame.texture)
        result.frame.velocity           = try device.createTexture({grid.width, grid.height, format: .Rgba16Float, mipmaps: false}, bytes(result.flow.toSlice()))
        result.frame.velocityDescriptor = try device.createTextureDescriptor(result.frame.velocity)
        result.frame.cells              = {1 / cast(f32, grid.width), 1 / cast(f32, grid.height)}
        if result.wet.count
        {
            let wet = ref result.frame.wetness
            wet.domain     = result.frame.domain
            wet.texture    = try device.createTexture({grid.width, grid.height, format: .Rgba16Float, mipmaps: false}, bytes(result.wet.toSlice()))
            wet.descriptor = try device.createTextureDescriptor(wet.texture)
        }

        return result
    }

    // Replaces the texture with the current simulation state before the next draw.
    // The grid origin, dimensions, cell size and whether wetness is stored must match creation.
    mtd update(simulation: *const ShallowWater) fail => try .updateSurface(simulation, 1)

    // Replaces the texture with the surface at [[Prism.ShallowWater.displayTime]].
    // Depth, discharge and transported foam interpolate between the last two
    // completed states. Residual wet marks use the last physical wetness sample.
    // The grid and wetness configuration must match creation.
    mtd updateInterpolated(simulation: *const ShallowWater) fail
    {
        try .updateSurface(simulation, cast(f32, simulation.displayFraction()))
    }

    // Updates the texture and measures the interpolation, packing and device-write phases.
    // With `interpolated` set, uses [[Prism.ShallowWater.displayTime]]. The returned CPU
    // durations include any blocking inside device writes. An asynchronous transfer can
    // still be in flight when this method returns. Fails as in [[Prism.ShallowWaterTexture.update]].
    mtd updateTimed(simulation: *const ShallowWater, interpolated = false)->ShallowWaterTextureTiming fail
    {
        var timing: ShallowWaterTextureTiming
        let blend = interpolated ? cast(f32, simulation.displayFraction()) : 1.0_f32
        try .updateSurface(simulation, blend, ref timing)
        return timing
    }

    private mtd updateSurface(simulation: *const ShallowWater, blend: f32, timing: maybe *ShallowWaterTextureTiming = null) fail
    {
        let grid = simulation.desc
        if not .frame.texture.isValid() or
           grid.width != .width or
           grid.height != .height or
           grid.origin != .origin or
           grid.cellSize != .cellSize
        {
            fail Errors.BadParameterError{"shallow-water texture needs its original grid geometry"}
        }

        if (.wet.count != 0) != (simulation.wetness.count != 0)
        {
            fail Errors.BadParameterError{"shallow-water texture needs its original wetness configuration"}
        }

        var clock: Time.Stopwatch
        var cells: [..] const Vector4 = simulation.cells.toSlice()
        if blend < 1
        {
            if timing
            {
                clock.start()
            }

            let previous = simulation.next.toSlice()
            .blended.resize(cells.count)
            for ref state, i in .blended
            {
                deref state = previous[i] + (cells[i] - previous[i]) * blend
            }

            cells = .blended.toSlice()
            if let measured = timing
            {
                measured.interpolationUs = clock.elapsedMicroseconds()
            }
        }

        .writeTexels(simulation, cells, timing)
        if timing
        {
            clock.restart()
        }

        try .device.writeTexture({.frame.texture}, bytes(.texels.toSlice()))
        try .device.writeTexture({.frame.velocity}, bytes(.flow.toSlice()))
        if .frame.wetness.texture.isValid()
        {
            try .device.writeTexture({.frame.wetness.texture}, bytes(.wet.toSlice()))
        }

        if let measured = timing
        {
            measured.uploadUs    = clock.elapsedMicroseconds()
            measured.uploadBytes = (.texels.count + .flow.count + .wet.count) * #sizeof(u16)
        }
    }

    // Borrows the latest uploaded surface for a [[Prism.WaterSurface]].
    mtd const surface()->ShallowWaterFrame
    {
        var result = .frame
        result.elevationTexels = .texels.toSlice()
        return result
    }

    // Borrows the latest wetness field for a view that draws only the solid surfaces.
    // Returns a zero field when the texture was created without wetting.
    mtd const surfaceWetness()->SurfaceWetnessField => .frame.wetness

    private mtd opDrop()
    {
        if .frame.texture.isValid()
        {
            .device.destroyDescriptor(.frame.descriptor)
            .device.destroyTexture(.frame.texture)
        }

        if .frame.velocity.isValid()
        {
            .device.destroyDescriptor(.frame.velocityDescriptor)
            .device.destroyTexture(.frame.velocity)
        }

        if .frame.wetness.texture.isValid()
        {
            .device.destroyDescriptor(.frame.wetness.descriptor)
            .device.destroyTexture(.frame.wetness.texture)
        }
    }

    private mtd writeTexels(simulation: *const ShallowWater, cells: [..] const Vector4, timing: maybe *ShallowWaterTextureTiming = null)
    {
        var clock: Time.Stopwatch
        if timing
        {
            clock.start()
        }

        let grid = simulation.desc
        let datum = .frame.elevationDatum
        .frame.domain = {grid.origin.x, grid.origin.y, 1 / (cast(f32, grid.width) * grid.cellSize),
                         1 / (cast(f32, grid.height) * grid.cellSize)}
        for cell, i in cells
        {
            let at     = i * 4
            let bed    = simulation.bed[i] - datum
            let height = cell.x > 0.003 ? bed + cell.x : dryElevation(simulation, cells, i, datum)
            let flow   = Vector2{cell.y, cell.z} / Math.max(cell.x, 0.018)
            .flow[at]       = half(flow.x)
            .flow[at + 1]   = half(flow.y)
            .flow[at + 2]   = 0
            .flow[at + 3]   = 0
            .texels[at]      = half(height)
            .texels[at + 1]  = half(cell.x)
            .texels[at + 2]  = half(cell.w / Math.max(cell.x, 0.00001))
            .texels[at + 3]  = 0
        }

        if let measured = timing
        {
            measured.stateUs = clock.elapsedMicroseconds()
        }

        .writeCurvature(simulation, cells)
        if let measured = timing
        {
            measured.curvatureUs = clock.elapsedMicroseconds() - measured.stateUs
        }

        let shift = grid.level - .frame.wetness.elevation
        for mark, i in simulation.wetness
        {
            // Premultiply the height. Filtering against dry texels should
            // reduce coverage without pulling the apparent mark toward zero.
            let at = i * 4
            .wet[at]     = half((mark.x + shift) * mark.y)
            .wet[at + 1] = half(mark.y)
            .wet[at + 2] = .texels[at]         // Current elevation, with the same filtering as the water.
            .wet[at + 3] = .texels[at + 1]     // Current wet depth.
        }

        if let measured = timing where .wet.count > 0
        {
            measured.wetnessUs = clock.elapsedMicroseconds() - measured.stateUs - measured.curvatureUs
        }
    }

    // Bake the symmetric derivative of the surface normal in the unused state
    // channel and the two spare flow channels. Weight it before interpolation
    // so a continuation of the mesh into dry ground cannot focus the sun.
    private mtd writeCurvature(simulation: *const ShallowWater, cells: [..] const Vector4)
    {
        let grid        = simulation.desc
        let inverseCell = 1 / (grid.cellSize * grid.cellSize)
        let width       = cast(u64, grid.width)
        let bed         = simulation.bed.toSlice()
        for z in 1 until grid.height - 1
        {
            let row = cast(u64, z) * width
            for x in 1 until grid.width - 1
            {
                let at   = row + x
                let wetX = Math.min(cells[at - 1].x, cells[at + 1].x)
                let wetZ = Math.min(cells[at - width].x, cells[at + width].x)
                let wetD = Math.min(cells[at - width - 1].x, cells[at + width + 1].x)
                let wet  = Math.min(cells[at].x, Math.min(Math.min(wetX, wetZ), wetD))
                if wet <= 0.012
                {
                    continue
                }

                let datum     = bed[at]
                let twice     = 2 * cells[at].x
                let across    = ((bed[at - 1] - datum) + cells[at - 1].x) +
                                ((bed[at + 1] - datum) + cells[at + 1].x)
                let along     = ((bed[at - width] - datum) + cells[at - width].x) +
                                ((bed[at + width] - datum) + cells[at + width].x)
                let diagonal  = ((bed[at - width - 1] - datum) + cells[at - width - 1].x) +
                                ((bed[at + width + 1] - datum) + cells[at + width + 1].x)
                let weight    = -Math.smoothstep(0.012, 0.08, wet)
                let mixed     = 0.5 * (diagonal + twice - across - along) * inverseCell
                .texels[at * 4 + 3] = half(Math.clamp((across - twice) * inverseCell, -2, 2) * weight)
                .flow[at * 4 + 2]   = half(Math.clamp(mixed, -2, 2) * weight)
                .flow[at * 4 + 3]   = half(Math.clamp((along - twice) * inverseCell, -2, 2) * weight)
            }
        }
    }

    // Extend the height of the wet surface just into dry cells. Interpolating
    // against the tops of obstacles would pull the water mesh up their walls.
    private func dryElevation(simulation: *const ShallowWater, cells: [..] const Vector4, i: u64, datum: f32)->f32
    {
        let width  = cast(u64, simulation.desc.width)
        let x      = i % width
        let west   = x > 0 ? i - 1 : i
        let east   = x + 1 < width ? i + 1 : i
        let north  = i >= width ? i - width : i
        let south  = i + width < cells.count ? i + width : i
        var height = 0.0_f32
        var count  = 0_u32
        for at in [west, east, north, south] where cells[at].x > 0.003
        {
            height += (simulation.bed[at] - datum) + cells[at].x
            count  += 1
        }

        let surface = count > 0 ? height / cast(f32, count) : simulation.desc.level - datum
        return Math.min(surface, simulation.bed[i] - datum)
    }

    private func bytes(texels: [..] const u16)->[..] const u8
    {
        return Swag.makeSlice(cast([*] const u8, texels.buffer), texels.count * #sizeof(u16))
    }

    private func half(value: f32)->u16 => cast(u16, Gpu.CpuTexel.floatToHalf(Math.clamp(value, -65504, 65504)))
}
