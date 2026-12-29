#global #[Swag.StrictSafety]

using Core, Core.Math, Core.Math.Simd

struct GpuPaintTable
{
    buffer:     Gpu.BufferHandle
    descriptor: Gpu.Descriptor
    capacity:   u64
}

struct GpuPaintTables
{
    gradient: GpuPaintTable
    stops:    GpuPaintTable
    atlas:    GpuPaintTable
    effects:  GpuPaintTable
}

struct GpuMask
{
    image:    GpuTexture
    depth:    u64
    frame:    u64
    retained: bool
}

func paintBytes!{T}(values: [..] const T)->[..] const u8
    where result from values
{
    #[Swag.Trusted("The bytes are those of the elements of 'values', and every caller gives records of numbers that a shader reads")]
    {
        return Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(T))
    }
}

func dropTable(device: Gpu.IDevice, table: GpuPaintTable)
{
    if table.buffer.isValid()
    {
        device.destroyDescriptor(table.descriptor)
        device.destroyBuffer(table.buffer)
    }
}

func brushSource(brush: BrushBinding)->DeviceShaders.BrushSource
{
    switch #complete brush.type
    {
    case .SolidColor:     return .Solid
    case .Texture:        return brush.uvMode == .FillSubRect ? .AtlasRect : .Texture
    case .LinearGradient: return .Linear
    case .RadialGradient: return .Radial
    case .SweepGradient:  return .Sweep
    case .Hatch:          return .Hatch
    }
}

private func spreadMode(spread: GradientSpread)->DeviceShaders.SpreadMode
{
    switch #complete spread
    {
    case .Clamp:  return .Clamp
    case .Repeat: return .Repeat
    case .Mirror: return .Mirror
    }
}

private func gpuGradient(brush: BrushBinding, stops: u32)->DeviceShaders.GradientData
{
    let tr    = brush.radialTransform
    let focus = brush.radialFocus
    return {
        radialTransform: [tr.x, tr.y, tr.z, tr.w],
        start: [brush.gradientStart.x, brush.gradientStart.y],
        end: [brush.gradientEnd.x, brush.gradientEnd.y],
        radii: [brush.gradientRadius0, brush.gradientRadius1],
        angles: [brush.gradientAngle0, brush.gradientAngle1],
        focus: [focus.x, focus.y, focus.z],
        stops: stops, first: cast(u32, brush.gradientStopStart), count: cast(u32, brush.gradientStopCount),
        spread: spreadMode(brush.gradientSpread)}
}

internal impl RenderGpu
{
    mtd uploadTable(table: *GpuPaintTable, list: *Gpu.CommandList, bytes: [..] const u8)->Gpu.Descriptor fail
    {
        if not bytes.count
        {
            return {}
        }

        if bytes.count > table.capacity
        {
            let device   = unwrap .device
            let capacity = Math.roundUpToPowerOf2(Math.max(bytes.count, 4096))
            let buffer   = try device.createBuffer({size: capacity, usage: .Storage | .CopyDest}, [])
            defer #fail device.destroyBuffer(buffer)
            let descriptor = try device.createBufferDescriptor(buffer, 0, capacity)
            dropTable(device, deref table)
            deref table = {buffer, descriptor, capacity}
        }

        try .stageBuffer(list, table.buffer, bytes)
        return table.descriptor
    }

    mtd preparePaintData(painter: *const Painter, record: *GpuPaintRecording, slot: u32) fail
        where ends record.list
    {
        #assert(#sizeof(GradientStop) == #sizeof(DeviceShaders.GradientStop))
        var gradientCount, atlasCount: u64
        for cmd in painter.commandBuffer where cmd.op is .BindTexture0
        {
            switch brushSource(cmd.texture0)
            {
            case .Linear, .Radial, .Sweep: gradientCount += 1
            case .AtlasRect: atlasCount += 1
            default:         break
            }
        }

        let glyphSpace = .glyphUploadBudget(painter)
        let stopBytes  = paintBytes(painter.gradientStops.toSlice())
        let bytes      = painter.vertexBuffer.count * #sizeof(VertexLayout) + stopBytes.count +
                         gradientCount * #sizeof(DeviceShaders.GradientData) + atlasCount * #sizeof(DeviceShaders.AtlasData)
        try .beginUploads(bytes + glyphSpace + 5 * 16, slot)

        let tables = ref .tables[slot]
        let stops  = try .uploadTable(ref tables.stops, ref record.list, stopBytes)
        var gradients: Array!{DeviceShaders.GradientData}
        var atlases:   Array!{DeviceShaders.AtlasData}
        gradients.reserve(gradientCount)
        atlases.reserve(atlasCount)
        for cmd in painter.commandBuffer where cmd.op is .BindTexture0
        {
            let brush  = cmd.texture0
            let source = brushSource(brush)
            switch source
            {
            case .Linear, .Radial, .Sweep:
                if brush.gradientStopStart > painter.gradientStops.count or
                   brush.gradientStopCount > painter.gradientStops.count - brush.gradientStopStart
                {
                    fail RenderResourceError{"painter gradient stops are outside the recorded range"}
                }

                gradients.add(gpuGradient(brush, stops.index))

            case .AtlasRect:
                let image  = try .resolveTexture(brush.texture)
                let bounds = brush.texturePixelBounds
                atlases.add({
                    bounds: [bounds.x, bounds.y, bounds.z, bounds.w],
                    textureSize: [cast(f32, image.width), cast(f32, image.height)],
                    filter: brush.interpolationMode == .Linear ? .Linear : record.scale == 1 ? .Nearest : .Sharp,
                    bottomUp: image.bottomUp ? 1 : 0})

            default:
                break
            }
        }

        record.gradientBuffer = (try .uploadTable(ref tables.gradient, ref record.list, paintBytes(gradients.toSlice()))).index
        record.atlasBuffer    = (try .uploadTable(ref tables.atlas, ref record.list, paintBytes(atlases.toSlice()))).index
        let vertex = try .uploadVertices(painter, ref record.list, slot)
        if vertex.isValid()
        {
            record.list.setVertexBuffer(0, vertex, #sizeof(VertexLayout))
        }

        try .prepareGlyphEffects(painter, ref tables.effects, record)
    }

    mtd maskFor(width, height: s32, depth: u64, preserve = false)->GpuTexture fail
        where ends .masks
    {
        let frame = .frames.frameCount()
        for ref mask in .masks where not mask.retained and
                                     mask.depth == depth and
                                     mask.image.width == width and
                                     mask.image.height == height and
                                     (not preserve or mask.frame != frame)
        {
            mask.frame = frame
            return mask.image
        }

        let device = unwrap .device
        let handle = try device.createTexture({
            width: cast(u32, width), height: cast(u32, height),
            format: .R8, mipmaps: false, renderable: true},
                                              [])
        defer #fail device.destroyTexture(handle)
        let descriptor = try device.createTextureDescriptor(handle)
        let image      = GpuTexture{handle, descriptor, width, height, renderable: true, format: .R8}
        #[Swag.Trusted("The device is borrowed from the caller of 'create' and never lives in the storage of this array")]
        {
            .masks.add({image, depth, frame})
        }
        return image
    }

    mtd retireMasks()
        where ends .masks
    {
        let frame  = .frames.frameCount()
        let device = unwrap .device
        var index  = .masks.count
        #[Swag.Trusted("The device is borrowed from the caller of 'create' and never lives in the storage of this array")]
        {
            while index
            {
                index -= 1
                let mask = ref .masks[index]
                if not mask.retained and frame - mask.frame > .frames.count()
                {
                    device.destroyDescriptor(mask.image.descriptor)
                    device.destroyTexture(mask.image.handle)
                    .masks.removeAt(index)
                }
            }
        }
    }
}
