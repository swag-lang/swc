#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of [[traceReflections]].
struct ReflectionTracePush
{
    scene:       TraceScene
    view:        ConstElements!{ScreenView}
    depth:       Sampled
    normals:     Sampled
    parameters:  ConstElements!{ReflectionParameters}
    rays:        Texels!{.Rgba32F}
    radiance:    Texels!{.Rgba16F}
    probeVolume: u32     // Zero for none.
    cache:       u32     // The radiance cache of the probes, `NoCache` for none.
    misses:      u32
    proxyEdits:        u32    // Whether the view has observed a new proxy publication.
    previousProxyLow:  u32
    previousProxyHigh: u32
    virtualTextureFeedback: u32 // The producing view's missing-page table, or zero.
    imagePublications: U32x4    // Previous and current material image revisions, low word first.
}

const NoCache = 0xFFFFFFFF_u32

// Draws of an emitter for a hit.
//
// The hit of a mirror stands alone. The spatial filter and the temporal one bring together the draws of the rays around a broad
// lobe.
private const MirrorDraws = 16_u32
private const BroadDraws  = 8_u32

// Follows one of the rays that the screen has missed, and returns what the cache of the probes learns from it.
private func traceReflection!{Mode: TraceMode}(push: *const ReflectionTracePush)->CacheObservation
{
    let index = reflectionMissLane()
    if index >= bufferAt!{ReflectionMissHeader}(push.misses)[0].count
    {
        return {}
    }

    let pixel      = (bufferAt!{u32}(push.misses) + ReflectionMissOffset)[index]
    let parameters = reflectionParameters(push.parameters)
    let cell       = cast(S32x2, cast(U32x2, [pixel % parameters.raySize.x, pixel / parameters.raySize.x]))
    let rays       = push.rays.image()
    let view       = screenView(push.view)
    let p          = view.signalPixel(cell, parameters.scale, view.signalOffset(parameters.scale))
    let d          = push.depth.fetch(p).x
    let surface    = readGBuffer(push.normals, p)
    let position   = view.worldPosition(texelCenter(p, view.viewport.xy), d)
    let radiance   = push.radiance.image()

    // The shading replaces the traced light of a broad lobe with that of the probes where they cover the surface. Trace no ray
    // there, unless the cache learns from it. The stored metalness has four levels: count the highest one that it can stand for.
    if push.probeVolume != 0 and push.cache == NoCache
    {
        let share = probeReflectionShare(surface.roughness, Swag.min(surface.metallic + 1.0 / 6, 1))
        if share >= TracedProbeShare
        {
            let field = ProbeField{volume: push.probeVolume, data: bufferAt!{ProbeConstants}(push.probeVolume)[0].atlases.w}
            if share * field.coverage(position, surface.normal) >= TracedProbeShare
            {
                Swag.Shader.store(rays, cell, [0, 0, 0, -2])
                Swag.Shader.store(radiance, cell, splat4(0))
                return {}
            }
        }
    }

    let direction = Swag.Shader.load(rays, cell).xyz
    let alpha  = Swag.max(surface.roughness * surface.roughness, TracedMinAlpha)
    let depth  = view.linearDepth(d)
    let origin = traceOffset(view.rayStart(texelCenter(p, view.viewport.xy), d), surface.normal, direction)
    var tracer = Tracer!{Mode}{scene: push.scene, guard: [surface.normal.x, surface.normal.y, surface.normal.z, 1]}
    tracer.beginPanes(parameters.distance)
    let hit  = tracer.closest(origin, direction, parameters.distance)
    let pane = tracer.panesTransmission(hit.distance, direction)
    tracer.isThroughPanes = false
    tracer.guard = splat4(0)
    if not hit.isFound()
    {
        let sky = Swag.min(push.scene.surroundings(direction) * pane, ReflectionHalfMax)
        Swag.Shader.store(radiance, cell, [sky.x, sky.y, sky.z, 1])
        return {}
    }

    // The cone of the pixel grows along the path. For a rough lobe, filter only a part of its width: the rays around it average
    // the rest.
    let pixelAngle = 2 / (Swag.abs(view.projection.y) * view.viewport.y)
    let footprint  = (depth + hit.distance) * pixelAngle + hit.distance * Swag.min(0.1 * alpha, 0.02)
    const FactorOnly = (Mode & .CoverageFactors) != .None
    const Emitters = not FactorOnly or (Mode & .FactorMeshEmitters) != .None
    const UnlitOnly = (Mode & .UnlitScene) != .None
    const Parts = (UnlitOnly ? SurfaceParts.BaseColorOnly : (FactorOnly ? .MaterialFactors : .None)) |
                  ((Mode & .VirtualBaseColor) != .None ? SurfaceParts.VirtualBaseColor : .None)
    let s          = push.scene.surface!{Parts}(hit, direction, footprint, feedback: push.virtualTextureFeedback)
    var light: F32x3
    let isShaded   = s.isFront or (push.scene.materialFlags(s.material) & MaterialDoubleSided) != 0
    if isShaded and (UnlitOnly or s.isUnlit)
    {
        light = s.baseColor
    }
    else if not UnlitOnly and isShaded
    {
        light = tracer.punctualLight(ref s, -direction) + push.scene.indirectLight(ref s, -direction, push.probeVolume)
        if Emitters and push.scene.hasLitEmitters() and s.metallic < 1
        {
            var random  = TraceRandom.of(cast(U32x2, cell), cast(u32, view.camera.w), 8)
            let isBroad = alpha / pixelAngle >= 4 * cast(f32, parameters.scale)
            light += s.baseColor * ((1 - s.metallic) / Pi) * tracer.emitterIrradiance(s.position, s.geometric, s.normal, isBroad ? BroadDraws : MirrorDraws, ref random)
        }
    }

    var reactive = s.liveColor
    if not reactive and push.proxyEdits != 0
    {
        let publication = push.scene.proxyPublication(hit)
        reactive = publication.y > push.previousProxyHigh or
                   (publication.y == push.previousProxyHigh and publication.x > push.previousProxyLow)
    }

    if not reactive and Swag.vecAny(push.imagePublications.xy != push.imagePublications.zw)
    {
        if let table = push.scene.frame().materialTable where table
        {
            let publication = bufferAt!{MaterialConstants}(table)[s.material].imagePublication
            let previous = push.imagePublications.xy
            reactive = publication.y > previous.y or (publication.y == previous.y and publication.x > previous.x)
        }
    }

    let sent = Swag.min(light * pane, ReflectionHalfMax)
    Swag.Shader.store(rays, cell, [s.position.x, s.position.y, s.position.z, 1])
    Swag.Shader.store(radiance, cell, [sent.x, sent.y, sent.z, reactive ? 0.0_f32 : 1.0_f32])

    // The reflected hits improve the cache that the bounces of the probes and of the reflections read.
    return isShaded ? {true, radianceCacheCell(s.position), light} : {}
}

// Follows through the scene the rays that the screen has missed.
//
// A hit gets the emission of its material, the punctual lights with traced shadows and the light of the probes. A miss gets the
// light of the surroundings.
#[Swag.Shader.Compute(ReflectionSceneGroupSize)]
func traceReflections!{Mode: TraceMode}(push: ReflectionTracePush)
{
    let seen = traceReflection!{Mode}(ref push)

    // The gain of the display must never go back into the light of the probes.
    if push.cache != NoCache and push.probeVolume != 0
    {
        let volume = bufferAt!{ProbeConstants}(push.probeVolume)
        if cast #bit (F32x4, volume[0].params).z == 1
        {
            let field = ProbeField{volume: push.probeVolume, data: volume[0].atlases.w}
            radianceCachePublish(ref field, push.cache, seen)
        }
    }
}
