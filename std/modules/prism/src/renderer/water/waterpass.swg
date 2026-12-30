#global internal

using Core, Core.Math

private const WaterGridCount = 4_u32

struct WaterPipelines
{
    grids:          [WaterGridCount] BufferHandle
    spectrum:       WaterSpectrum
    details:        WaterDetail
    surface:        [32] PipelineHandle
    waterlineMask:  [32] PipelineHandle
    medium:         [32] PipelineHandle
    capture:        [2] PipelineHandle
    captureCaustic: [2] PipelineHandle
    projectCaustic: [2] PipelineHandle
    causticStorage: BufferHandle
    causticEntry:   Descriptor
    causticReserve: u64
}

impl WaterPipelines
{
    const Cells         = 32_u32
    const ShallowCells  = 64_u32
    const GridCells: [WaterGridCount] [2] u32 = [[Cells, Cells], [ShallowCells, ShallowCells],
                                                 [2 * ShallowCells, ShallowCells], [ShallowCells, 2 * ShallowCells]]
    const BlendFile     = #run swagFile("shallowblend.swg", #include("shaders/shallowblend.swg"))
    const SurfaceFile   = #run swagFile("water.swg", #include("shaders/water.swg"))
    const PlaceSwag     = #run kept(swagStage("placeWater", [SwagCommon, BlendFile, SurfaceFile]))
    const PaintSwag     = #run kept(swagStage("paintWater", [SwagCommon, BlendFile, SurfaceFile]))
    const MaskPlace     = #run kept(swagStage("placeWaterlineMask", [SwagCommon, BlendFile, SurfaceFile]))
    const MaskPaint     = #run kept(swagStage("paintWaterlineMask", [SwagCommon, BlendFile, SurfaceFile]))
    const MediumCover   = #run kept(swagStage("coverWaterMedium", [SwagCommon, BlendFile, SurfaceFile]))
    const MediumPaint   = #run kept(swagStage("paintWaterMedium", [SwagCommon, BlendFile, SurfaceFile]))
    const CaptureFiles  = #run swagFile("watercapture.swg", #include("shaders/watercapture.swg"))
    const CaptureSwag   = #run kept(swagStage("captureWaterScene", [SwagCommon, SwagLightShadows, BlendFile, CaptureFiles], [0, 0]))
    const CaptureMsSwag = #run kept(swagStage("captureWaterScene", [SwagCommon, SwagLightShadows, BlendFile, CaptureFiles], [1, 0]))
    const CombineSwag   = #run kept(swagStage("captureWaterScene", [SwagCommon, SwagLightShadows, BlendFile, CaptureFiles], [0, 1]))
    const CombineMsSwag = #run kept(swagStage("captureWaterScene", [SwagCommon, SwagLightShadows, BlendFile, CaptureFiles], [1, 1]))
    const CausticSwag   = #run kept(swagStage("projectWaterCaustics", [SwagCommon, SwagLightShadows, BlendFile, CaptureFiles], [0]))
    const CausticMsSwag = #run kept(swagStage("projectWaterCaustics", [SwagCommon, SwagLightShadows, BlendFile, CaptureFiles], [1]))

    mtd prepareSurface(device: IDevice, samples: u32)->PipelineHandle fail
    {
        try .details.prepare(device)

        let slot = Math.trailingZeros(samples)
        if not .surface[slot].isValid()
        {
            .surface[slot] = try device.createPipeline({
                shaders: {vertex: PlaceSwag, fragment: PaintSwag, name: "water"},
                cullMode: .None, depthTest: true, depthWrite: true, depthCompare: .LessEqual,
                attachments: {color: .Rgba16Float, samples: samples},
                pushConstantBytes: cast(u32, #sizeof(Shading.WaterPush))})
        }

        return .surface[slot]
    }

    mtd prepareWaterlineMask(device: IDevice, samples: u32)->PipelineHandle fail
    {
        let slot = Math.trailingZeros(samples)
        if not .waterlineMask[slot].isValid()
        {
            .waterlineMask[slot] = try device.createPipeline({
                shaders: {vertex: MaskPlace, fragment: MaskPaint, name: "waterline mask"},
                cullMode: .None, depthTest: true, depthWrite: true, depthCompare: .LessEqual,
                attachments: {color: .Rgba8, samples: samples},
                pushConstantBytes: cast(u32, #sizeof(Shading.WaterPush))})
        }

        return .waterlineMask[slot]
    }

    mtd prepareMedium(device: IDevice, samples: u32)->PipelineHandle fail
    {
        let slot = Math.trailingZeros(samples)
        if not .medium[slot].isValid()
        {
            .medium[slot] = try device.createPipeline({
                shaders: {vertex: MediumCover, fragment: MediumPaint, name: "water medium"},
                cullMode: .None, depthTest: false, depthWrite: false,
                attachments: {color: .Rgba16Float, samples: samples},
                pushConstantBytes: cast(u32, #sizeof(Shading.WaterPush))})
        }

        return .medium[slot]
    }

    // Refine the longer axis of a bounded shallow surface without losing detail across it.
    // A square surface or a camera-centered ocean uses the square grid.
    func gridSlot(surface: *const WaterSurface)->u32
    {
        if not surface.simulation.texture.isValid()
        {
            return 0
        }

        if surface.geometry == .Ocean
        {
            return 1
        }

        let half  = surface.halfSize
        let long  = Math.max(half.x, half.y)
        let short = Math.min(half.x, half.y)

        // The simulation's cells are square in world space. If the coarse mesh already
        // samples the longer axis at that density, extra vertices have little to resolve.
        let simulation = ref surface.simulation
        if long < 1.5 * short or 2 * long * simulation.domain.z <= ShallowCells * simulation.cells.x
        {
            return 1
        }

        return 2 + cast(u32, half.y > half.x)
    }

    mtd prepareGrid(device: IDevice, slot: u32)->BufferHandle fail
    {
        let grid = ref .grids[slot]
        if not grid.isValid()
        {
            let cells = GridCells[slot]
            deref grid = try createGrid(device, cells[0], cells[1])
        }

        return deref grid
    }

    private func createGrid(device: IDevice, width, height: u32)->BufferHandle fail
    {
        let rings = width == height
        let half  = width / 2

        // The ring has the same vertices as the square center grid, without its inner square.
        var indices: Array!{u16}
        indices.reserve(width * height * 6 + (rings ? (width * height - half * half) * 6 : 0))
        for pattern in rings ? 2 : 1
        {
            for y in height
            {
                for x in width
                {
                    if pattern and
                       x >= half / 2 and
                       x < half + half / 2 and
                       y >= half / 2 and
                       y < half + half / 2
                    {
                        continue
                    }

                    let first = cast(u16, y * (width + 1) + x)
                    let next  = first + cast(u16, width + 1)
                    indices.add([first, next, first + 1, first + 1, next, next + 1])
                }
            }
        }

        let bytes = Swag.makeSlice(cast([*] const u8, indices.toSlice().buffer), indices.count * #sizeof(u16))
        return try device.createBuffer({size: bytes.count, usage: .Index}, bytes)
    }

    mtd prepareCapture(device: IDevice, multisampled, caustics: bool)->PipelineHandle fail
    {
        let slot     = cast(u32, multisampled)
        let pipeline = caustics ? ref .captureCaustic[slot] : ref .capture[slot]
        if not pipeline.isValid()
        {
            let fragment = caustics ? (multisampled ? CombineMsSwag : CombineSwag) : (multisampled ? CaptureMsSwag : CaptureSwag)
            deref pipeline = try device.createPipeline({
                shaders: {vertex: CoverScreenSwag, fragment: fragment, name: "watercapture"},
                cullMode: .None, depthTest: false, depthWrite: false,
                attachments: {color: .Rgba16Float, samples: 1, depth: false, colorCount: 2, extraColors: [.R32Float, .Rgba8, .Rgba8]},
                pushConstantBytes: cast(u32, #sizeof(Shading.WaterCapturePush))})
        }

        return deref pipeline
    }

    mtd prepareCaustics(device: IDevice, multisampled: bool)->PipelineHandle fail
    {
        let pipeline = ref .projectCaustic[cast(u32, multisampled)]
        if not pipeline.isValid()
        {
            deref pipeline = try device.createPipeline({
                shaders: {vertex: CoverScreenSwag, fragment: multisampled ? CausticMsSwag : CausticSwag, name: "water caustics"},
                cullMode: .None, depthTest: false, depthWrite: false,
                attachments: {color: .Rg16Float, samples: 1, depth: false},
                pushConstantBytes: cast(u32, #sizeof(Shading.WaterCausticPush))})
        }

        return deref pipeline
    }

    mtd uploadCausticBodies(device: IDevice, bodies: [..] const Shading.WaterCausticBody) fail
    {
        let bytes = bodies.count * #sizeof(Shading.WaterCausticBody)
        if bytes > .causticReserve
        {
            let buffer = try device.createBuffer({size: bytes, usage: .Storage}, [])
            defer #fail device.destroyBuffer(buffer)
            let entry = try device.createBufferDescriptor(buffer, 0, bytes)
            device.destroyDescriptor(.causticEntry)
            device.destroyBuffer(.causticStorage)
            .causticStorage = buffer
            .causticEntry   = entry
            .causticReserve = bytes
        }

        try device.writeBuffer(.causticStorage, 0, Swag.makeSlice(cast([*] const u8, bodies.buffer), bytes))
    }

    mtd release(device: IDevice)
    {
        for pipeline in .surface where pipeline.isValid()
        {
            device.destroyPipeline(pipeline)
        }

        for pipeline in .waterlineMask where pipeline.isValid()
        {
            device.destroyPipeline(pipeline)
        }

        for pipeline in .medium where pipeline.isValid()
        {
            device.destroyPipeline(pipeline)
        }

        for pipeline in .capture where pipeline.isValid()
        {
            device.destroyPipeline(pipeline)
        }

        for pipeline in .captureCaustic where pipeline.isValid()
        {
            device.destroyPipeline(pipeline)
        }

        for pipeline in .projectCaustic where pipeline.isValid()
        {
            device.destroyPipeline(pipeline)
        }

        for grid in .grids where grid.isValid()
        {
            device.destroyBuffer(grid)
        }

        device.destroyDescriptor(.causticEntry)
        device.destroyBuffer(.causticStorage)
        .spectrum.release(device)
        .details.release(device)
        deref me = {}
    }
}

struct WaterCapturePass
{
    pipeline:    PipelineHandle
    source:      GraphResource
    depth:       GraphResource
    colorCopy:   GraphResource
    depthCopy:   GraphResource
    caustics:    GraphResource
    samples:     u32
    background:  Vector4
    guide:       Vector4
    sampler:     u32
}

impl IRenderPass for WaterCapturePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let source = graph.textureDescriptor(.source).index
        let depth  = .depth.isValid() ? graph.depthDescriptor(.depth).index : 0
        let focus  = .caustics.isValid() ? graph.textureDescriptor(.caustics).index : 0
        let views: [2] TextureView = [{graph.texture(.colorCopy)}, {graph.texture(.depthCopy)}]
        commands.beginTexturePass(views, {})
        commands.setPipeline(.pipeline)
        commands.setPushConstants(Shading.WaterCapturePush{tables: [source, depth, focus, .samples],
                                                           background: vectorOf(.background), guide: vectorOf(.guide), sampler: .sampler})
        commands.draw(3)
        commands.endPass()
    }
}

struct WaterCausticPass
{
    const InlineBodies = 8
    #assert(InlineBodies * #sizeof(Shading.WaterCausticBody) <= GraphRecords.RecordBytes)

    pipeline: PipelineHandle
    depth:    GraphResource
    output:   GraphResource
    extent:   Shading.U32x2
    samples:  u32
    view:     Shading.WaterCausticView
    bodies:   [InlineBodies] Shading.WaterCausticBody
}

impl IRenderPass for WaterCausticPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var view = .view
        if view.bodies == 0
        {
            view.bodies = graph.writeRecord(commands, .bodies)
        }

        let record = graph.writeRecord(commands, view)
        let depth  = graph.depthDescriptor(.depth).index
        commands.beginTexturePass([{graph.texture(.output)}], {})
        commands.setPipeline(.pipeline)
        commands.setPushConstants(Shading.WaterCausticPush{extent: .extent, depth: depth, samples: .samples, view: record})
        commands.draw(3)
        commands.endPass()
    }
}

struct WaterPass
{
    pipeline:      PipelineHandle
    indexBuffer:   BufferHandle
    gridSlot:      u32
    target:        GraphResource
    opaqueColor:   GraphResource
    opaqueDepth:   GraphResource
    constants:     Shading.WaterConstants
    phaseCenter:   [2] f64                // Absolute XZ of the geometry's local center.
    sampler:       u32
    environment:   u32
    cubeSampler:   u32
    lastLevel:     u32
    spectrum:      Shading.WaterSpectrumPush
    rowPass:       WaterSpectrumPass
    columnPass:    WaterSpectrumPass
    repeatSampler: u32
    detailMap:     u32
    simulation:    ShallowWaterFrame
    shallow:       [2] GraphResource
    mask:          GraphResource
    maskLevels:    u32
    canImmerse:    bool
    clipsSurface:  bool
}

private func waterTexturePhase(cycles: f64)->f32 => cast(f32, Math.wrap(cycles, 0_f64, 1_f64))

private func waterDot(a, b: Vector2)->f64 => cast(f64, a.x) * b.x + cast(f64, a.y) * b.y

private func waterDot(a: [2] f64, b: Vector2)->f64 => a[0] * b.x + a[1] * b.y

// Snap to the same ocean grid from any render origin. Keep the eye local
// while rounding so small camera movements survive far from the world origin.
private func waterSnap(eye, step: f32, origin: f64)->f32
{
    if origin == 0
    {
        return Math.floor(eye / step) * step
    }

    let width  = cast(f64, step)
    let offset = Math.wrap(origin, 0_f64, width)
    return cast(f32, Math.floor((cast(f64, eye) + offset) / width) * width - offset)
}

impl WaterPass
{
    func of(surface: *const WaterSurface, d: *const ViewDraw, environment: Shading.EnvironmentConstants, sun: RenderLight, waterline: struct {medium, clips: bool}, margin: f32)->WaterPass
    {
        let exposure = d.frame.exposure.x
        let grid     = d.world.renderOriginXZ()
        var center   = surface.center
        var baseCell = 0.0_f32
        var result: WaterPass
        result.simulation = surface.simulation
        result.gridSlot   = WaterPipelines.gridSlot(surface)
        let simulated = surface.simulation.texture.isValid()
        result.canImmerse   = waterline.medium
        result.clipsSurface = waterline.clips and not d.cameraFrame.isOrthographic()
        if surface.geometry == .Ocean
        {
            baseCell = Math.clamp(surface.wavelength / 24, 0.16, 0.75)
            if simulated
            {
                let cellSize = surface.simulation.cells.x / surface.simulation.domain.z
                baseCell = Math.clamp(cellSize, 0.14, 0.5)
            }

            let snap = baseCell * 4
            center = {waterSnap(d.eye.x, snap, grid[0]), waterSnap(d.eye.z, snap, grid[1])}
            let far         = d.cameraFrame.farPlane + snap
            let innerExtent = baseCell * (simulated ? WaterPipelines.ShallowCells : WaterPipelines.Cells) / 2
            var extent      = innerExtent
            while extent < far and result.lastLevel < 15
            {
                extent *= 2
                result.lastLevel += 1
            }

            if result.clipsSurface
            {
                let offset = Vector2{d.eye.x, d.eye.z} - center
                let chop   = 3 * surface.waveHeight + surface.shore.runup + 1 + 3 * surface.breaker.height
                let reach  = Math.max(Math.abs(offset.x), Math.abs(offset.y)) + margin + chop

                // The camera is normally well inside the center grid, so no
                // farther ring can cross the lens before its near plane.
                result.maskLevels = reach < innerExtent ? 0 : result.lastLevel
            }
        }

        let constants = ref result.constants
        let suspended = surface.turbidityTint * surface.turbidity
        let absolute: [2] f64 = [grid[0] + center.x, grid[1] + center.y]
        result.phaseCenter = absolute
        constants.viewProjection        = d.frame.viewProjection
        constants.inverseViewProjection = d.frame.inverseViewProjection
        constants.environmentRotation   = environment.rotation
        constants.eye                   = [d.eye.x, d.eye.y, d.eye.z, waterTexturePhase(d.request.waterTime * 0.62)]
        constants.origin                = [center.x, surface.elevation, center.y, baseCell]
        constants.shallowDomain         = vectorOf(surface.simulation.domain)
        constants.shallowTexel          = [surface.simulation.cells.x, surface.simulation.cells.y, surface.simulation.elevationDatum, 0]
        constants.bounds                = [surface.halfSize.x, surface.halfSize.y, 0, 0]
        constants.flow                  = [surface.current.x, surface.current.y, surface.roughness, surface.shore.runup]
        constants.absorption            = [surface.absorption.x, surface.absorption.y, surface.absorption.z, 0]
        constants.scattering            = [surface.scattering.x, surface.scattering.y, surface.scattering.z, surface.foam]
        constants.suspended             = [suspended.x, suspended.y, suspended.z, surface.turbidity]
        constants.viewport              = [cast(f32, d.width), cast(f32, d.height), d.cameraFrame.isOrthographic() ? 1.0_f32 : 0.0, 0]
        constants.sky                   = cast(Shading.F32x4, [0.25, 0.37, 0.51, 0]) * exposure
        constants.sky.w                 = Math.max(environment.params.y - 1, 0)
        constants.ground                = cast(Shading.F32x4, [0.026, 0.036, 0.049, 0]) * exposure
        constants.ground.w              = surface.reflectionDistance
        constants.sunlight.w            = environment.params.x * exposure
        constants.sunDirection          = [0, 1, 0, 0]
        if sun.live
        {
            constants.sunDirection = [-sun.direction.x, -sun.direction.y, -sun.direction.z, 1]
            constants.sunlight.xyz = cast(Shading.F32x3, [sun.radiance.x, sun.radiance.y, sun.radiance.z]) * exposure
        }

        const Gravity = 9.80665_f32
        const Tau     = 6.283185307179586_f64
        func wrapped(phase: f64, cycle = Tau)->f32 => cast(f32, phase - Math.floor(phase / cycle) * cycle)
        if surface.shore.slope > 0
        {
            let offshore  = surface.shore.offshore.normalized()
            let shoreline = (center - surface.shore.origin).dot(offshore) * surface.shore.slope
            let frequency = Tau / surface.shore.period
            constants.shore    = [offshore.x, offshore.y, shoreline, surface.shore.slope]
            constants.bounds.z = cast(f32, frequency / (surface.shore.slope * Math.sqrt(Gravity)))
            constants.bounds.w = wrapped(frequency * d.request.waterTime, Tau * 8)
        }

        // Disperse wavelengths and directions around the wind. Limit steepness before the
        // horizontal Gerstner map folds, independent of the view and of its tessellation.
        let wind = surface.wind.lengthSquared() > 0 ? surface.wind.normalized() : Vector2{1, 0}
        constants.wind = [wind.x, wind.y, surface.waveHeight, surface.rippleStrength]
        let across      = Vector2{-wind.y, wind.x}
        let wavelengths = [1.0_f32, 0.71, 0.49, 0.37, 0.26, 0.17]
        let weights     = [0.40_f32, 0.22, 0.15, 0.11, 0.08, 0.04]
        let spread      = [0.0_f32, 0.32, -0.47, 0.76, -0.88, 0.58]
        let height      = Math.min(surface.waveHeight, surface.wavelength * 0.075)
        for i in wavelengths.count
        {
            let direction = (wind + across * spread[i]).normalized()
            let k         = cast(f32, Tau / (surface.wavelength * wavelengths[i]))
            let wave      = direction * k
            let omega     = Math.sqrt(Gravity * k) + wave.dot(surface.current)
            let phase     = waterDot(absolute, wave) - omega * d.request.waterTime + 1.71 * i
            constants.waves[i] = [wave.x, wave.y, height * weights[i], wrapped(phase)]
        }

        waterTextureMotion(constants, absolute, surface.current, wind, d.request.waterTime)
        let wavelength = surface.wavelength
        if surface.geometry == .Ocean and surface.waveHeight > 0
        {
            constants.cascadeLengths = [8 * wavelength, 2 * wavelength, 0.5 * wavelength, 0]
            let seconds = cast(f32, d.request.waterTime)
            let remainder = cast(f32, d.request.waterTime - seconds)
            result.spectrum = {patch: [constants.cascadeLengths.xyz, 0.75],
                               wind: [wind.x, wind.y, seconds, height],
                               current: [surface.current.x, surface.current.y, wavelength, remainder]}
            let lengths = [constants.cascadeLengths.x, constants.cascadeLengths.y, constants.cascadeLengths.z]
            for size, band in lengths
            {
                let x = absolute[0] / size
                let z = absolute[1] / size
                constants.cascadeOrigins[band] = [waterTexturePhase(x), waterTexturePhase(z), 0, 0]
            }
        }

        let crest = surface.breaker
        if simulated and crest.height > 0.016
        {
            let offshore = crest.offshore.normalized()
            constants.breaker     = [crest.center.x, crest.center.y, crest.elevation, crest.height]
            constants.breakerFlow = [offshore.x, offshore.y, crest.plunge, crest.halfWidth]
            for section, i in crest.sections
            {
                constants.breakerSections[i] = [section.x, section.y, section.z, 0]
            }
        }

        result.environment = environment.maps[0]
        result.cubeSampler = environment.samplers[0]
        return result
    }

    private func waterTextureMotion(constants: *Shading.WaterConstants, center: [2] f64, current, wind: Vector2, seconds: f64)
    {
        let across = Vector2{0.61, 0.79}
        let along  = Vector2{-0.79, 0.61}
        let rippleX = (center[0] - (cast(f64, current.x) + 0.31 * wind.x) * seconds) / 3.2
        let rippleZ = (center[1] - (cast(f64, current.y) + 0.31 * wind.y) * seconds) / 3.2
        let secondX = waterDot(center, across) / 5.3 + (0.035 * wind.y - waterDot(current, across) / 5.3) * seconds
        let secondZ = waterDot(center, along) / 5.3 + (0.035 * wind.x - waterDot(current, along) / 5.3) * seconds
        constants.ripplePhases = [waterTexturePhase(rippleX), waterTexturePhase(rippleZ),
                                  waterTexturePhase(secondX), waterTexturePhase(secondZ)]

        let speed = current.length()
        let direction = current.normalizedOrZero()
        let lateral = Vector2{-direction.y, direction.x}
        let streakX = waterDot(center, lateral) * 0.42
        let streakZ = (waterDot(center, direction) - cast(f64, speed) * seconds) * 0.11
        constants.streamPhases = [waterTexturePhase(center[0] * 0.76), waterTexturePhase(center[1] * 0.76),
                                  waterTexturePhase(streakX), waterTexturePhase(streakZ)]
    }

    mtd const causticBody(seconds: f64)->Shading.WaterCausticBody
    {
        let clearExtinction = Core.Math.Vector3{.constants.absorption.x + .constants.scattering.x,
                                                .constants.absorption.y + .constants.scattering.y,
                                                .constants.absorption.z + .constants.scattering.z}
        let attenuation = Math.max(Swag.vecDot(vectorOf(clearExtinction), Shading.Luminance), 0.10)
        let origin = .constants.origin
        let wind   = .constants.wind
        let flow   = .constants.flow
        let broadX = (.phaseCenter[0] - (cast(f64, flow.x) + 0.31 * wind.x) * seconds) / 3.2
        let broadZ = (.phaseCenter[1] - (cast(f64, flow.y) + 0.31 * wind.y) * seconds) / 3.2
        let fineX  = (.phaseCenter[0] - (cast(f64, flow.x) + 0.13 * wind.x) * seconds) / 1.47
        let fineZ  = (.phaseCenter[1] - (cast(f64, flow.y) + 0.13 * wind.y) * seconds) / 1.47
        return {origin: origin, bounds: [.constants.bounds.xy, attenuation, .simulation.elevationDatum], shore: .constants.shore,
                flow: [waterTexturePhase(fineX), waterTexturePhase(fineZ), .constants.suspended.w, flow.w],
                capillary: [waterTexturePhase(broadX), waterTexturePhase(broadZ), 0, wind.w],
                shallowDomain: .constants.shallowDomain,
                maps: [.simulation.descriptor.index, .simulation.velocityDescriptor.index, 0, 0]}
    }

    // Bound the near rectangle with the local elevation range before picking
    // either camera-specific pass.
    private func cameraWaterline(surface: *const WaterSurface, eye: Vector3, margin: f32)->struct {medium, clips: bool}
    {
        let p     = Vector2{eye.x, eye.z}
        let local = p - surface.center
        if surface.geometry == .Bounded and
           (Math.abs(local.x) > surface.halfSize.x + margin or
            Math.abs(local.y) > surface.halfSize.y + margin)
        {
            return {false, false}
        }

        if surface.simulation.texture.isValid()
        {
            let domain = surface.simulation.domain
            let uv     = (p - Vector2{domain.x, domain.y}) * Vector2{domain.z, domain.w}
            let halo   = Vector2{domain.z, domain.w} * margin
            if uv.x >= -halo.x and uv.y >= -halo.y and uv.x <= 1 + halo.x and uv.y <= 1 + halo.y
            {
                let cells = WaterPipelines.GridCells[WaterPipelines.gridSlot(surface)]
                let meshCell = surface.geometry == .Ocean ? Math.clamp(surface.simulation.cells.x / domain.z, 0.14, 0.5)
                               : 2 * Math.max(surface.halfSize.x / cells[0], surface.halfSize.y / cells[1])
                let fold   = surface.breaker.height
                let radius = margin + meshCell + (fold > 0.016 ? 0.7 + 3 * fold : 0.0_f32)
                let range  = surface.simulation.elevationRange(p, radius)
                if range.known
                {
                    if range.dry
                    {
                        return {false, false}
                    }

                    let close = eye.y <= range.high + margin + 1.5 * fold
                    return {close, close and eye.y >= range.low - margin}
                }

                return {true, true}
            }
        }

        let span  = 3 * surface.waveHeight + surface.shore.runup + margin
        let delta = eye.y - surface.elevation
        return {delta <= span, Math.abs(delta) <= span}
    }
}

impl WaterPass
{
    mtd const makePush(graph: *const RenderGraph, commands: *CommandList)->Shading.WaterPush
    {
        let cells = WaterPipelines.GridCells[.gridSlot]
        var push  = Shading.WaterPush{constants: graph.writeRecord(commands, .constants),
                                      scene: graph.textureDescriptor(.opaqueColor).index,
                                      depth: .opaqueDepth.isValid() ? graph.textureDescriptor(.opaqueDepth).index : 0,
                                      sampler: .sampler, firstLevel: 0, lastLevel: .lastLevel,
                                      environment: .environment, environmentSampler: .cubeSampler,
                                      repeatSampler: .repeatSampler, detailMap: .detailMap,
                                      simulation: .simulation.descriptor.index, gridCells: [cells[0], cells[1]], velocity: .simulation.velocityDescriptor.index}
        if .columnPass.cascades[0].isValid()
        {
            for image, band in .columnPass.cascades
            {
                push.displacement[band] = graph.textureDescriptor(image).index
            }
        }

        return push
    }
}

struct WaterMediumPass
{
    water:    *const WaterPass
    pipeline: PipelineHandle
}

impl IRenderPass for WaterMediumPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var push = .water.makePush(graph, commands)
        if .water.mask.isValid()
        {
            push.waterlineMask = graph.textureDescriptor(.water.mask).index
        }

        commands.resumePass(graph.target(.water.target))
        commands.setPipeline(.pipeline)
        commands.setPushConstants(push)
        commands.draw(3)
        commands.endPass()
    }
}

struct WaterlineMaskPass
{
    water:    *const WaterPass
    pipeline: PipelineHandle
}

impl IRenderPass for WaterlineMaskPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var push = .water.makePush(graph, commands)
        push.lastLevel = .water.maskLevels
        commands.beginPass(graph.target(.water.mask), {})
        commands.setPipeline(.pipeline)
        .water.drawGrid(commands, push)
        commands.endPass()
    }
}

impl WaterPass
{
    mtd const drawGrid(commands: *CommandList, parameters: Shading.WaterPush)
        where ends commands.commands
    {
        var push        = parameters
        let cells       = push.gridCells
        let gridIndices = cells.x * cells.y * 6
        commands.setIndexBuffer(.indexBuffer, .U16)
        commands.setPushConstants(push)
        commands.drawIndexed(gridIndices)
        if push.lastLevel
        {
            push.firstLevel = 1
            commands.setPushConstants(push)
            commands.drawIndexed(gridIndices - gridIndices / 4, first: gridIndices, instances: push.lastLevel)
        }
    }
}

impl IRenderPass for WaterPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.resumePass(graph.target(.target))
        commands.setPipeline(.pipeline)
        .drawGrid(commands, .makePush(graph, commands))
        commands.endPass()
    }
}

internal impl Renderer
{
    mtd declareViewWater(d: *ViewDraw) fail
    {
        if not d.request.waterBodies.count or .settings.hideSurfaces
        {
            return
        }

        let passes      = unwrap d.passes
        let water       = ref passes.waterPasses
        let planes      = CullPlanes.from(matrixOf(d.frame.viewProjection))
        let environment = .baker.record(unwrap .frameEnvironment)
        var sun         = .frameSun()
        var lightSlot   = Swag.U32.Max
        if .lighting and not d.neutral
        {
            if sun.live and .lightGrid.lightCount()
            {
                let lights = d.world.lights.records.toSlice()
                let slot   = solarLightSlot(lights, sun)
                let index  = slot < lights.count ? .lightGrid.lightIndex(cast(u32, slot)) : cast(u32, .lightGrid.gpuLights.count) - 1
                for light, position in .lightGrid.directional where light == index
                {
                    lightSlot = cast(u32, position)
                    break
                }
            }

            if lightSlot == Swag.U32.Max
            {
                sun       = {}
                lightSlot = .lightGrid.brightestDirectional()
                if lightSlot != Swag.U32.Max
                {
                    let light = ref .lightGrid.gpuLights[.lightGrid.directional[lightSlot]]
                    sun = {live: true, kind: .Directional, direction: vector3Of(light.direction), radiance: vector3Of(light.intensity)}
                }
            }
        }

        let near       = d.cameraFrame.nearPlane
        let lensExtent = d.cameraFrame.nearSectionExtent()
        let margin     = d.cameraFrame.isOrthographic() ? Math.max(near * 2.5, lensExtent) : lensExtent
        for ref body in d.request.waterBodies
        {
            let waterline = WaterPass.cameraWaterline(body, d.eye, margin)
            let waveReach = body.waveHeight + body.shore.runup
            let bounds    = WorldBox{{body.center.x, body.elevation, body.center.y},
                                     {body.halfSize.x + waveReach, Math.max(waveReach, 0.001), body.halfSize.y + waveReach}}

            // A submerged view still needs the medium when its surface is behind the view.
            if waterline.medium or
               body.geometry == .Ocean or
               body.simulation.texture.isValid() or
               planes.classify(bounds) != .Outside
            {
                water.add(WaterPass.of(body, d, environment, sun, waterline, margin))
            }
        }

        if water.isEmpty()
        {
            return
        }

        let graph       = ref .graph
        let pipeline    = try .water.prepareSurface(.device, d.sceneColorDesc.samples)
        let depth       = d.gbuffer.isValid() ? d.gbuffer : (d.sceneColorDesc.sampledDepth ? d.sceneColor : GraphResource{})
        let samples     = depth.id == d.sceneColor.id ? d.sceneColorDesc.samples : 1
        let opaqueColor = graph.createTexture("water opaque radiance", {d.width, d.height, format: .Rgba16Float, mipmaps: false, renderable: true})
        let opaqueDepth = graph.createTexture("water opaque depth", {d.width, d.height, format: .R32Float, mipmaps: false, renderable: true})
        let details   = graph.importTexture("water surface detail", .water.details.texture, .ShaderRead)
        let FFT       = WaterSpectrum.supported(.device.features())
        var grids:    [WaterGridCount] GraphResource
        var fields:   HashTable!{u64, #type [2] GraphResource}
        var immersed: maybe *WaterPass
        for ref pass in deref water
        {
            pass.pipeline = pipeline
            let simulated = pass.simulation.texture.isValid()
            let slot = pass.gridSlot
            pass.indexBuffer = try .water.prepareGrid(.device, slot)
            if not grids[slot].isValid()
            {
                grids[slot] = graph.importBuffer("water grid indices", pass.indexBuffer)
            }

            if simulated
            {
                let id = pass.simulation.texture.id
                if let found = fields.tryFind(id)
                {
                    pass.shallow = found.value
                }
                else
                {
                    pass.shallow = [graph.importTexture("shallow-water state", pass.simulation.texture, .ShaderRead),
                                    graph.importTexture("shallow-water velocity and curvature", pass.simulation.velocity, .ShaderRead)]
                    discard fields.add(id, pass.shallow)
                }
            }

            pass.target        = d.sceneColor
            pass.opaqueColor   = opaqueColor
            pass.opaqueDepth   = depth.isValid() ? opaqueDepth : GraphResource{}
            pass.sampler       = .clampEntry.index
            pass.repeatSampler = .defaultEntry.index
            pass.detailMap     = .water.details.entry.index

            if depth.isValid() and
               pass.canImmerse and
               (not immersed or pass.constants.origin.y > immersed.constants.origin.y)
            {
                immersed = pass
            }
        }

        var caustics: GraphResource
        if depth.isValid() and sun.live and sun.direction.y < 0 and not d.neutral
        {
            caustics = try .declareWaterCaustics(d, depth, samples, water.toSlice(), sun, lightSlot)
        }

        let copyPass    = ref passes.waterCapture
        let copy        = try .water.prepareCapture(.device, samples > 1, caustics.isValid())
        deref copyPass  = {pipeline: copy, source: d.sceneColor, depth: depth, colorCopy: opaqueColor,
                           depthCopy: opaqueDepth, samples: samples, caustics: caustics, background: passes.copyPass.background}
        let copied = graph.addPass("water scene capture")
        graph.read(copied, d.sceneColor)
        if depth.isValid()
        {
            graph.use(copied, depth, .DepthRead)
        }

        if caustics.isValid()
        {
            let ortho = d.cameraFrame.isOrthographic() ? 0.09 / d.cameraFrame.lens.y : 0
            copyPass.guide   = {1 / cast(f32, (d.width + 1) / 2), 1 / cast(f32, (d.height + 1) / 2), ortho, 0}
            copyPass.sampler = .clampEntry.index
            graph.read(copied, caustics)
        }

        graph.write(copied, opaqueColor)
        graph.write(copied, opaqueDepth)
        passes.recorders.add(copyPass)

        if let body = immersed
        {
            if FFT and body.spectrum.wind.w > 0
            {
                try .water.spectrum.prepare(.device)
                .water.spectrum.declare(graph, ref body.rowPass, ref body.columnPass, body.spectrum)
                passes.recorders.add(ref body.rowPass)
                passes.recorders.add(ref body.columnPass)
            }

            if body.clipsSurface
            {
                let samples = d.sceneColorDesc.samples
                body.constants.viewport.w = 1 / near
                body.mask = graph.createTarget("waterline coverage", {d.width, d.height, samples: samples, format: .Rgba8, sampled: true}, descriptors: true)
                let mask = ref passes.waterlineMask
                deref mask = {body, try .water.prepareWaterlineMask(.device, samples)}
                let crossed = graph.addPass("waterline mask", recordSlots: 1)
                graph.use(crossed, grids[body.gridSlot], .VertexInput)
                for image in body.columnPass.cascades where image.isValid()
                {
                    graph.read(crossed, image)
                }

                if body.shallow[0].isValid()
                {
                    graph.read(crossed, body.shallow[0])
                }

                graph.write(crossed, body.mask)
                passes.recorders.add(mask)
            }

            let medium = ref passes.waterMedium
            deref medium = {body, try .water.prepareMedium(.device, d.sceneColorDesc.samples)}
            let shaded = graph.addPass("water camera medium", recordSlots: 1)
            graph.read(shaded, d.sceneColor)
            graph.read(shaded, opaqueColor)
            graph.read(shaded, opaqueDepth)
            if body.mask.isValid()
            {
                graph.read(shaded, body.mask)
            }

            for image in body.columnPass.cascades where image.isValid()
            {
                graph.read(shaded, image)
            }

            if body.shallow[0].isValid()
            {
                graph.read(shaded, body.shallow[0])
            }

            graph.write(shaded, d.sceneColor)
            passes.recorders.add(medium)
        }

        for ref pass in deref water
        {
            if FFT and pass.spectrum.wind.w > 0 and not pass.columnPass.cascades[0].isValid()
            {
                try .water.spectrum.prepare(.device)
                .water.spectrum.declare(graph, ref pass.rowPass, ref pass.columnPass, pass.spectrum)
                passes.recorders.add(ref pass.rowPass)
                passes.recorders.add(ref pass.columnPass)
            }

            let shaded = graph.addPass("water surface", recordSlots: 1)
            graph.read(shaded, d.sceneColor)
            graph.read(shaded, opaqueColor)
            graph.read(shaded, details)
            if depth.isValid()
            {
                graph.read(shaded, opaqueDepth)
            }

            for image in pass.columnPass.cascades where image.isValid()
            {
                graph.read(shaded, image)
            }

            for field in pass.shallow where field.isValid()
            {
                graph.read(shaded, field)
            }

            graph.use(shaded, grids[pass.gridSlot], .VertexInput)
            graph.write(shaded, d.sceneColor)
            passes.recorders.add(pass)
        }
    }

    private mtd declareWaterCaustics(d: *const ViewDraw, depth: GraphResource, samples: u32,
                                     water: [..] const WaterPass, sun: RenderLight, lightSlot: u32)->GraphResource fail
    {
        let strength = Math.saturate(Math.max(sun.radiance.x, Math.max(sun.radiance.y, sun.radiance.z)) / 1.5)
        if strength <= 0
        {
            return {}
        }

        var bodies: Array!{Shading.WaterCausticBody}
        for ref pass in water where pass.constants.wind.w > 0 or pass.simulation.texture.isValid()
        {
            bodies.add(pass.causticBody(d.request.waterTime))
        }

        if bodies.isEmpty()
        {
            return {}
        }

        let graph  = ref .graph
        let passes = unwrap d.passes
        let output = graph.createTexture("water projected caustics", {(d.width + 1) / 2, (d.height + 1) / 2,
                                                                     format: .Rg16Float, mipmaps: false, renderable: true})
        let pass = ref passes.waterCaustics
        deref pass = {pipeline: try .water.prepareCaustics(.device, samples > 1), depth: depth,
                      output: output, extent: [d.width, d.height], samples: samples}
        with pass.view
        {
            .inverseProjection = water[0].constants.inverseViewProjection
            .viewProjection    = water[0].constants.viewProjection
            .sun               = [-sun.direction.x, -sun.direction.y, -sun.direction.z, strength]
            .screen            = [1 / cast(f32, d.width), 1 / cast(f32, d.height), 0, 0]
            .count             = cast(u32, bodies.count)
            .sampler           = me.clampEntry.index
            .repeatSampler     = me.defaultEntry.index
            .curvature         = me.water.details.curvatureEntry.index
        }

        let projected = graph.addPass("water caustics", recordSlots: bodies.count <= WaterCausticPass.InlineBodies ? 2 : 1)
        graph.use(projected, depth, .DepthRead)
        graph.write(projected, output)
        graph.read(projected, graph.importTexture("capillary slope differences", .water.details.curvature, .ShaderRead))
        for ref body in water where body.simulation.texture.isValid()
        {
            for field in body.shallow where field.isValid()
            {
                graph.read(projected, field)
            }
        }

        if bodies.count <= WaterCausticPass.InlineBodies
        {
            for body, i in bodies
            {
                pass.bodies[i] = body
            }
        }
        else
        {
            // Views submit in order. Device-memory writes follow previous draws
            // that read this buffer, and its old descriptor survives a resize.
            try .water.uploadCausticBodies(.device, bodies.toSlice())
            pass.view.bodies = .water.causticEntry.index
            graph.read(projected, graph.importBuffer("water caustic bodies", .water.causticStorage))
        }

        if lightSlot != Swag.U32.Max and .lightGrid.descriptor.isValid()
        {
            pass.view.lightData = .lightGrid.descriptor.index
            pass.view.lightSlot = lightSlot
            for shadow in [d.atlas, d.virtualPool] where shadow.isValid()
            {
                graph.read(projected, shadow)
            }
        }

        passes.recorders.add(pass)
        return output
    }
}
