#global private

using Core, Core.Math

struct DecalCandidatesPush
{
    decals, points, output: u32
}

#[Swag.Shader.Compute(16)]
func countDecalCandidates(push: DecalCandidatesPush)
{
    using Shading
    let index = Swag.Shader.globalInvocationId().x
    let place = bufferAt!{F32x4}(push.points)[index].xyz
    let range = decalCandidates(bufferAt!{F32x4}(push.decals), place)
    writableAt!{u32}(push.output)[index] = range.y - range.x
}

#test
{
    const ProjectorCount = 10000_u32
    let cube = Bounds{{-1, -1, -1}, {1, 1, 1}}
    var thin = Matrix4x4.createScale({0.0002, 0.0003, 0.0004})
    thin.m[1, 0] = 0.0003
    thin.m[3, 0] = 768
    thin.m[3, 1] = -512
    thin.m[3, 2] = 256

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    for transform, scenario in [Matrix4x4.createIdentity(), thin]
    {
        var scene: Scene
        scene.materials.add(Material{})
        for _ in ProjectorCount
        {
            scene.decals.add({boxToWorld: transform, material: 0})
        }

        expect renderer.uploadDecals(ref scene)
        if scenario == 0
        {
            const Cells = 4 * 4 * 4
            const Rows  = Shading.DecalGridHeaderRows + Cells + 4 * ProjectorCount + Cells * ProjectorCount / 4
            Swag.require(renderer.decalGrid.count == Rows)
        }

        let bounds = cube.transformed(transform)
        let center = transform.transformPoint({})
        let inner  = transform.transformPoint({0.99, -0.99, 0.99})

        // The inverse dot can lose some precision at the translated projector's faces.
        let dx = Vector3{Math.max(bounds.size().x * 4, 0.02), 0, 0}
        let dy = Vector3{0, Math.max(bounds.size().y * 4, 0.02), 0}
        let dz = Vector3{0, 0, Math.max(bounds.size().z * 4, 0.02)}
        let samples: [16] Vector3 = [
            center, inner, bounds.min, bounds.max,
            {bounds.min.x, center.y, center.z}, {bounds.max.x, center.y, center.z},
            {center.x, bounds.min.y, center.z}, {center.x, bounds.max.y, center.z},
            {center.x, center.y, bounds.min.z}, {center.x, center.y, bounds.max.z},
            bounds.min - dx, bounds.max + dx,
            bounds.min - dy, bounds.max + dy,
            bounds.min - dz, bounds.max + dz]

        var points: [16] Vector4
        for point, i in samples
        {
            points[i] = {point.x, point.y, point.z, 1}
        }

        var trial: StageTrial
        trial.add(device.contents[renderer.decalGrid.buffer.id - 1].toSlice())
        trial.add(points)
        trial.addEmpty(samples.count * #sizeof(u32))
        trial.run!{DecalCandidatesPush}({compute: Swag.Shader.of!{DecalCandidatesPush, .Compute}(countDecalCandidates)}, {}, func(push: *DecalCandidatesPush, tables: [..] const u32)
        {
            push.decals = tables[0]
            push.points = tables[1]
            push.output = tables[2]
        })

        let counts = cast([*] const u32, trial.results[2].storage())
        for i in samples.count
        {
            let wanted = i < 10 ? ProjectorCount : 0
            Swag.require(counts[i] == wanted, Format.toString("point % at % visits % candidates, expected %", i, samples[i], counts[i], wanted))
        }
    }
}

struct DecalSurfacePush
{
    decals, material, output: u32
}

#[Swag.Shader.Compute(1)]
func readDecalSurface(push: DecalSurfacePush)
{
    using Shading
    var surface = SurfaceCore{normal: [1, 0, 0]}
    surface.projectDecals(push.decals, push.material, [0, -0.5, -0.5], [1, 0, 0], [0, 0, 0.01], [0, 0.01, 0])
    let output = writableAt!{F32x4}(push.output)
    output[0] = withAlpha(surface.baseColor, surface.roughness)
    output[1] = withAlpha(surface.normal, surface.metallic)
}

// Three maps on one projector independently address three texels. A covering one faces against its depth, whatever the surface.
#test
{
    for covers in [false, true]
    {
        var scene: Scene
        var paint = Material{metallic: 1, roughness: 1}
        paint.setTexture(.BaseColor, {texture: 0, transform: {offset: {1, 0}, scale: {-1, 1}}})
        paint.setTexture(.MetallicRoughness, {texture: 0, transform: {offset: {0, 0.5}}})
        paint.setTexture(.Normal, {texture: 0, transform: {offset: {0.5, 1}, rotation: Angle.fromDegrees(90)}})
        scene.materials.add(paint)
        scene.decals.add({boxToWorld: Matrix4x4.createIdentity(), material: 0, coversRelief: covers})
        var device: RecordingDevice
        var renderer = expect Renderer.create(ref device, {quality: .Reference})
        expect renderer.uploadDecals(ref scene)
        let materials = [Shading.MaterialConstants.from(paint)]
        let texels: [4] Shading.F32x4 = [[0.5, 0.5, 0.15, 1], [0.8, 0.2, 0.35, 1],
                                          [0.5, 0.85, 0.75, 1], [0.75, 0.5, 0.12, 1]]
        var trial: StageTrial
        trial.add(device.contents[renderer.decalGrid.buffer.id - 1].toSlice())
        trial.add(materials)
        trial.addEmpty(2 * #sizeof(Shading.F32x4))
        trial.addTexture(2, 2, .Rgba32Float, texels)
        const MapsWord = cast(u32, #offsetof(Shading.MaterialConstants.maps) / 4)
        for slot in [TextureSlot.BaseColor, TextureSlot.MetallicRoughness, TextureSlot.Normal]
        {
            let map = MapsWord + 2 * cast(u32, slot)
            trial.links.add({1, map, 3})
            trial.links.add({1, map + 1, 4})
        }

        trial.run!{DecalSurfacePush}({compute: Swag.Shader.of!{DecalSurfacePush, .Compute}(readDecalSurface)}, {},
                                   func(push: *DecalSurfacePush, tables: [..] const u32)
        {
            push.decals   = tables[0]
            push.material = tables[1]
            push.output   = tables[2]
        })

        let result = cast([*] const Shading.F32x4, trial.results[2].storage())
        Swag.check(Math.abs(result[0].x - 0.8) < 0.0001 and Math.abs(result[0].y - 0.2) < 0.0001, "base color ignored its mirrored coordinates")
        Swag.check(Math.abs(result[0].w - 0.85) < 0.0001 and Math.abs(result[1].w - 0.75) < 0.0001, "roughness and metalness ignored their offset")
        Swag.check(Math.abs(result[1].z - (covers ? 0.5 : 0.4472136)) < 0.0001, "the normal ignored its rotated coordinates")
        Swag.check(Math.abs(result[1].x - (covers ? -0.8660254 : 0.8944272)) < 0.0001, "the decal kept the wrong relief")
    }
}
