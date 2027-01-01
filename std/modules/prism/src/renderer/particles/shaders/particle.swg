#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

struct ParticleVertex
{
    #[Swag.Shader.Position]
    clip:   F32x4
    place:  F32x3
    corner: F32x2
    color:  F32x4
    effect: F32x3
}

// A radial offset in units of the puff's radius, along the axes of its billboard.
private func particleOffset(view: Columns4x4, corner: F32x2)->F32x3
{
    let right = normalize([view[0].x, view[1].x, view[2].x])
    let up    = normalize([view[0].y, view[1].y, view[2].y])
    return right * corner.x + up * corner.y
}

#[Swag.Shader.Vertex]
func placeParticle(push: ForwardPush)->ParticleVertex
{
    let id = cast(u32, Swag.Shader.vertexIndex())
    let record = id / 6
    if push.visibilityDraw != 0 and (bufferAt!{u32}(push.visibilityDraw)[record] & push.draw) == 0
    {
        return {clip: [0, 0, 2, 1]}
    }

    const Corners: [6] F32x2 = [[-1, -1], [1, -1], [1, 1], [-1, -1], [1, 1], [-1, 1]]
    let corner   = Corners[id % 6]
    let particle = bufferAt!{ParticleRecord}(push.drawTable)[record]
    let view     = frameAt(push.frame).viewProjection
    let trail    = cast(u32, particle.effect.z)
    var place: F32x3
    var color    = particle.color
    if trail != 0
    {
        let records = bufferAt!{ParticleRecord}(push.drawTable)
        let tip     = records[trail]
        if corner.y > 0
        {
            place = tip.sphere.xyz + records[trail + 1].sphere.xyz * corner.x
            color = tip.color
        }
        else
        {
            place = particle.sphere.xyz + tip.effect.xyz * corner.x
        }
    }
    else
    {
        place = particle.sphere.xyz + particleOffset(view, corner) * particle.sphere.w
    }

    let effect: F32x3 = [particle.effect.x, particle.effect.y, trail != 0 ? 1.0_f32 : 0.0_f32]
    return {transform(view, withAlpha(place, 1)), place, corner, color, effect}
}

private func particleSoftFade(frame: *const FrameConstants, at: F32x4, depth: u32, distance: f32)->f32
{
    if depth == 0 or distance <= 0
    {
        return 1
    }

    let z = fetchTexel(depth, cast(S32x2, at.xy)).x
    if z >= 1
    {
        return 1
    }

    let view = frame.inverseViewProjection
    let gap  = frame.isOrthographic() ? (z - at.z) * frame.lens.y : 1 / (view[2].w * (z * 2 - 1) + view[3].w) - frame.viewDepth(at)
    return clamp(gap / distance, 0.0_f32, 1.0_f32)
}

private func particleLamp!{Directional: bool}(lights: *const SceneLights, light: LightRecord, surface: *const ShadowSurface, lobe: F32x4)->F32x3
{
    let toward   = light.toward(surface.place)
    let distance = Swag.sqrt(Swag.max(Swag.vecDot(toward, toward), 1e-8))
    var response = clamp(Swag.vecDot(lobe.xyz, toward) / distance + lobe.w, 0.0_f32, 1.0_f32)
    #static if not Directional
    {
        if lobe.w > 0
        {
            response *= light.window(distance) * light.falloff(toward) * light.opening(toward).share
        }
    }

    if response <= 0
    {
        return splat3(0)
    }

    let visible = lights.casterVisibility!{Directional, false, true, false}(ref light, surface)
    return light.centerIlluminance(toward) * visible * response
}

private func particleLighting(frame: *const FrameConstants, push: *const ForwardPush, surface: ShadowSurface, pixel, corner: F32x2, ribbon: bool)->F32x3
{
    if frame.exposure.y > 0
    {
        return splat3(1)
    }

    let sky     = Sky{ref frame.environment, false}
    var ambient = sky.diffuse(surface.normal)
    if push.probeVolume != 0
    {
        let field = ProbeField{volume: push.probeVolume, data: push.probeData}
        let probe = field.irradiance(surface.place, surface.normal, surface.normal)
        ambient = mix(ambient, probe.xyz / Pi, probe.w)
    }

    var incident = frame.lightColor.xyz * Swag.max(Swag.vecDot(surface.normal, frame.lightDirection.xyz), 0)
    if push.lightData != 0
    {
        let lights = SceneLights{descriptor: push.lightData}
        let list   = lights.listAt(surface.place, pixel)
        if list.directional == 0 and list.count == 0
        {
            return ambient + incident / Pi
        }

        // A round puff keeps the sphere's mean projected cosine at its center.
        // The chord midpoint gives a gradient toward the lamp.
        let lobe = ribbon ? withAlpha(surface.normal, 0) : withAlpha(particleOffset(frame.viewProjection, corner) * 0.25, 0.25)
        for i in list.directional
        {
            incident += particleLamp!{true}(ref lights, lights.directionalLight(ref list, i), ref surface, lobe)
        }

        for i in Swag.min(list.count, 8_u32)
        {
            incident += particleLamp!{false}(ref lights, lights.localLight(ref list, i), ref surface, lobe)
        }
    }

    return ambient + incident / Pi
}

private func shadeParticle(input: *const ParticleVertex, push: *const ForwardPush, frame: *const FrameConstants, at: F32x4)->F32x4
{
    let dx = Swag.Shader.dFdx(input.place)
    let dy = Swag.Shader.dFdy(input.place)
    if not isInLayer(frame, at)
    {
        Swag.Shader.discardFragment()
    }

    let ribbon   = input.effect.z > 0.5
    let radius   = ribbon ? input.corner.x * input.corner.x : Swag.vecDot(input.corner, input.corner)
    let coverage = Swag.max(1 - radius, 0)
    let alpha    = input.color.w * coverage * coverage * particleSoftFade(frame, at, push.material, input.effect.y)
    if alpha <= 0
    {
        Swag.Shader.discardFragment()
    }

    let normal  = normalize(frame.towardCamera(input.place))
    let surface = ShadowSurface{input.place, normal, dx, dy, frame.viewDepth(at)}
    let color   = input.color.xyz * (particleLighting(frame, push, surface, at.xy, input.corner, ribbon) + input.effect.x)
    return withAlpha(throughFog(frame, color, input.place, at) * frame.exposure.x, alpha)
}

#[Swag.Shader.Fragment, Swag.Shader.EarlyDepthTest]
func paintParticle(input: ParticleVertex, push: ForwardPush)->F32x4
{
    let shaded = shadeParticle(ref input, ref push, frameAt(push.frame), Swag.Shader.fragmentPosition())
    return withAlpha(storedLight(shaded.xyz * shaded.w), shaded.w)
}

#[Swag.Shader.Fragment, Swag.Shader.EarlyDepthTest]
func captureParticle(input: ParticleVertex, push: ForwardPush)->CapturedTail
{
    let at     = Swag.Shader.fragmentPosition()
    let frame  = frameAt(push.frame)
    let shaded = shadeParticle(ref input, ref push, frame, at)
    return captureBlended(frame, at, shaded)
}
