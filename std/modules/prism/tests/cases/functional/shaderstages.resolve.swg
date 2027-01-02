#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A comparison must include visible material tones between black and saturation.
func requireSurfaceTones(image: *const Pixel.Image)
{
    var tones = 0_u32
    for y in image.height
    {
        for x in image.width
        {
            let pixel = image.pixelColor(x, y)
            let peak = Math.max(pixel.r, pixel.g, pixel.b)
            tones += peak > 16 and peak < 240 ? 1_u32 : 0_u32
        }
    }
    Swag.require(tones > image.width * image.height / 100, "the comparison contains unsaturated surface tones")
}

// The resolve of the visibility buffer, which rebuilds the surface of each pixel from its triangle.
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    var renderer = expect createLightingRenderer(device)
    var trial    = LightTrial{device, ref renderer}
    var settings = lightingSettings()
    settings.environmentIntensity = 1
    settings.visibilityBuffer     = true

    // The triangle, then its maps, whose levels follow the gradients of the triangle, and the normals beside the pixel.
    var scene = layeredScene()
    discard trial.render(ref scene, settings)
    var mapped = bodyOf()
    mapped.normalScale = 0.5
    readMaps(ref mapped, [.BaseColor, .MetallicRoughness, .Normal, .Occlusion])
    scene.materials[0] = mapped
    scene.materials[1] = mapped
    discard trial.render(ref scene, settings)

    // A label that the scene projects on both.
    var label = bodyOf(0.2)
    readMaps(ref label, [.BaseColor, .Normal])
    scene.materials.add(label)
    scene.decals.add({boxToWorld: Matrix4x4.createTranslation({0.3, 0.4, 0.5}), material: 2})
    discard trial.render(ref scene, settings)

    // The normals of the G-buffer, and the triangles that a compute shader rasterizes.
    settings.screenSpace.enabled = true
    discard trial.render(ref scene, settings)
    settings.screenSpace.enabled = false
    settings.softwareRaster      = true
    discard trial.render(ref scene, settings)

    // A coat with its own normals, on fibers and a mask.
    var coat = mapped
    coat.clearcoat   = {factor: 0.8, roughness: 0.15}
    coat.anisotropy  = {strength: 0.8, rotation: Angle.fromDegrees(30)}
    coat.alphaMode   = .Mask
    coat.alphaCutoff = 0.7
    readMaps(ref coat, [.ClearcoatNormal, .ClearcoatRoughness])
    scene.materials[0] = coat
    scene.materials[1] = coat
    discard trial.render(ref scene, settings)

    // Another set of coordinates, turned, the colors of the vertices, and flat faces that both sides show.
    var plain = mapped
    plain.doubleSided = true
    plain.setTexture(.BaseColor, {texture: 0, texCoord: 1, transform: {rotation: Angle.fromDegrees(20), scale: {1.5, 0.8}}})
    scene.materials[0] = plain
    scene.materials[1] = plain
    for ref primitive in scene.meshes[0].primitives
    {
        var turned: Array!{Vector2}
        for place, i in primitive.positions
        {
            turned.add({place.y + place.z, place.x})
            primitive.colors.add({0.5 + cast(f32, i % 3) * 0.2, 1, 0.8, 1})
        }

        primitive.texCoordSets.add(#move turned)
        primitive.normals.clear()
    }

    discard trial.render(ref scene, settings)
    settings.shadows.enabled = false
    settings.globalIllumination.enabled = true
    discard trial.render(ref scene, settings)
}

// The split preserves standard materials with different maps and coverage in the same frame.
#[Swag.TestTag("visibility.split")]
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    var renderer = expect createLightingRenderer(device)
    var trial = LightTrial{device, ref renderer}
    var settings = openSettings()
    settings.visibilityBuffer = true
    var scene = layeredScene()
    var material = bodyOf()
    material.emissive = {0.15, 0.05, 0.1}
    material.specular.factor = 0.375
    readMaps(ref material, [.BaseColor, .MetallicRoughness, .Occlusion])
    scene.materials[0] = material
    var masked = material
    masked.alphaMode = .Mask
    masked.alphaCutoff = 0.6
    masked.normalScale = 0.5
    readMaps(ref masked, [.Normal])
    scene.materials[1] = masked

    for shadowed in [false, true]
    {
        settings.shadows.enabled = shadowed
        renderer.splitVisibility = false
        let original = trial.render(ref scene, settings)
        requireSurfaceTones(ref original)
        let control = trial.render(ref scene, settings)
        var controlLargest = 0
        for y in original.height
        {
            for x in original.width
            {
                let a = original.pixelColor(x, y)
                let b = control.pixelColor(x, y)
                controlLargest = Math.max(controlLargest, Math.abs(cast(s32, a.r) - b.r), Math.abs(cast(s32, a.g) - b.g), Math.abs(cast(s32, a.b) - b.b))
            }
        }
        Swag.require(controlLargest == 0, "the comparison view is stable")
        renderer.splitVisibility = true
        let split = trial.render(ref scene, settings)
        Swag.require(livePasses(ref renderer, "visibility surface") == 1, "the split surface pass ran")
        var selected = 0_u32
        for pipeline in renderer.visibilityGroups
        {
            let key = renderer.pipelines.key(pipeline)
            if key.storedSurface
            {
                selected += 1
                let lightingBits = ShaderKey.ProbesBit | ShaderKey.FilteredLightBit | ShaderKey.PunctualOnlyBit |
                                   ShaderKey.NoShadowMapsBit | ShaderKey.PointLightsOnlyBit
                Swag.require(not key.has(lightingBits), "the material key does not depend on lighting")
            }
        }
        Swag.require(selected >= 2, "both standard material permutations use the surface pass")

        var largest = 0
        for y in original.height
        {
            for x in original.width
            {
                let a = original.pixelColor(x, y)
                let b = split.pixelColor(x, y)
                let delta = Math.max(Math.abs(cast(s32, a.r) - b.r), Math.abs(cast(s32, a.g) - b.g), Math.abs(cast(s32, a.b) - b.b))
                if delta > largest
                {
                    largest = delta
                }
            }
        }

        Swag.require(largest <= 1, "the split keeps the standard material's light")
    }

    // A layered material keeps its original resolve beside standard lighting.
    masked.clearcoat = {factor: 0.8, roughness: 0.2}
    scene.materials[1] = masked
    renderer.splitVisibility = false
    let original = trial.render(ref scene, settings)
    requireSurfaceTones(ref original)
    renderer.splitVisibility = true
    let mixed = trial.render(ref scene, settings)
    var standard, fallback: u32
    for pipeline in renderer.visibilityGroups
    {
        if renderer.pipelines.key(pipeline).storedSurface
        {
            standard += 1
        }
        else
        {
            fallback += 1
        }
    }
    Swag.require(standard > 0 and fallback > 0, "both resolve paths draw the same frame")
    var largest = 0
    for y in original.height
    {
        for x in original.width
        {
            let a = original.pixelColor(x, y)
            let b = mixed.pixelColor(x, y)
            largest = Math.max(largest, Math.abs(cast(s32, a.r) - b.r), Math.abs(cast(s32, a.g) - b.g), Math.abs(cast(s32, a.b) - b.b))
        }
    }
    Swag.require(largest <= 1, "the layered fallback and standard lighting keep their pixels")

    // Authored material code and colored dielectric reflectance also feed the shared lighting.
    const Authored = """
        func shadeMaterial(input: *const MaterialShaderInput, surface: *MaterialShaderSurface)
        {
            surface.specularTint = [0.4 + input.parameters.x, 0.7, 0.9]
            surface.emission = [0.03, 0.1, 0.2]
        }
        """
    let shader = scene.addMaterialShader("Colored", Authored)
    material.materialShader = shader
    scene.materials[0] = material
    masked.clearcoat = {}
    masked.specular.color = {0.7, 0.9, 1}
    scene.materials[1] = masked
    renderer.splitVisibility = false
    let authoredOriginal = trial.render(ref scene, settings)
    requireSurfaceTones(ref authoredOriginal)
    renderer.splitVisibility = true
    let authoredShared = trial.render(ref scene, settings)
    var authored, colored: u32
    for pipeline in renderer.visibilityGroups
    {
        let key = renderer.pipelines.key(pipeline)
        if key.storedSurface
        {
            authored += key.materialShader ? 1_u32 : 0_u32
            colored += key.materialShader ? 0_u32 : 1_u32
        }
    }
    Swag.require(authored > 0 and colored > 0, "authored and colored materials use shared lighting")
    largest = 0
    for y in authoredOriginal.height
    {
        for x in authoredOriginal.width
        {
            let a = authoredOriginal.pixelColor(x, y)
            let b = authoredShared.pixelColor(x, y)
            largest = Math.max(largest, Math.abs(cast(s32, a.r) - b.r), Math.abs(cast(s32, a.g) - b.g), Math.abs(cast(s32, a.b) - b.b))
        }
    }
    Swag.require(largest <= 1, "authored and colored materials keep their light")
}

// The split also preserves the recorded G-buffer normal used with screen-space effects.
#[Swag.TestTag("visibility.split.gbuffer")]
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    var renderer = expect createLightingRenderer(device)
    var trial = LightTrial{device, ref renderer}
    var settings = openSettings()
    settings.visibilityBuffer = true
    settings.screenSpace.enabled = true
    settings.screenSpace.occlusion.enabled = false
    settings.screenSpace.diffuse.enabled = false
    settings.screenSpace.reflections.enabled = false
    var scene = layeredScene()
    var material = bodyOf()
    material.normalScale = 0.5
    readMaps(ref material, [.BaseColor, .Normal, .MetallicRoughness])
    scene.materials[0] = material
    scene.materials[1] = material

    renderer.materialOnce = false
    renderer.splitVisibility = false
    let original = trial.render(ref scene, settings)
    requireSurfaceTones(ref original)
    renderer.splitVisibility = true
    let split = trial.render(ref scene, settings)
    Swag.require(renderer.visibilityInGBuffer, "the visibility identities share the G-buffer")
    Swag.require(livePasses(ref renderer, "visibility surface") == 1)
    var largest = 0
    for y in original.height
    {
        for x in original.width
        {
            let a = original.pixelColor(x, y)
            let b = split.pixelColor(x, y)
            largest = Math.max(largest, Math.abs(cast(s32, a.r) - b.r), Math.abs(cast(s32, a.g) - b.g), Math.abs(cast(s32, a.b) - b.b))
        }
    }
    Swag.require(largest <= 1, "the split preserves lighting with the G-buffer")
}

// The screen-space passes read the materials that the resolve evaluates as they read those of the rasterization: a standard
// one, a cutout, and a layered one that lights itself.
#[Swag.TestTag("visibility.split.guides")]
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    var renderer = expect createLightingRenderer(device)
    var trial = LightTrial{device, ref renderer}
    var settings = openSettings()
    settings.visibilityBuffer = true
    settings.screenSpace.enabled = true
    settings.screenSpace.diffuse.enabled = false
    settings.environmentIntensity = 1
    var scene = layeredScene()
    var material = bodyOf()
    material.normalScale = 0.5
    material.roughness = 0.2
    readMaps(ref material, [.BaseColor, .Normal, .MetallicRoughness])
    scene.materials[0] = material
    var masked = material
    masked.alphaMode = .Mask
    masked.alphaCutoff = 0.6
    scene.materials[1] = masked

    var previous = 0_u64
    for layered in [false, true]
    {
        if layered
        {
            material.clearcoat = {factor: 0.8, roughness: 0.2}
            scene.materials[0] = material
        }

        for reflections in [false, true]
        {
            settings.screenSpace.occlusion.enabled   = not reflections
            settings.screenSpace.reflections.enabled = reflections
            renderer.materialOnce = false
            discard trial.render(ref scene, settings)
            let original = trial.render(ref scene, settings)
            requireSurfaceTones(ref original)
            Swag.require(renderer.visibilityInGBuffer and not renderer.materialOnceActive)
            renderer.materialOnce = true
            discard trial.render(ref scene, settings)
            let once = trial.render(ref scene, settings)
            Swag.require(renderer.materialOnceActive, "the resolve fills the G-buffer")
            Swag.require(livePasses(ref renderer, "visibility surface") == 1)
            var recorded = 0_u32
            for state in renderer.recordedDraws.pipelines where state.resolve != PipelineCache.Missing
            {
                Swag.require(renderer.pipelines.key(state.gbuffer).isMotionOnly(), "the rasterization leaves the material to the resolve")
                recorded += 1
            }
            Swag.require(recorded != 0)

            // The two evaluations differ in the derivatives of the maps at the edges of the triangles.
            var largest, total: s32
            var tones = 0_u64
            for y in original.height
            {
                for x in original.width
                {
                    let a = original.pixelColor(x, y)
                    let b = once.pixelColor(x, y)
                    let delta = Math.max(Math.abs(cast(s32, a.r) - b.r), Math.abs(cast(s32, a.g) - b.g), Math.abs(cast(s32, a.b) - b.b))
                    largest = Math.max(largest, delta)
                    total += delta
                    tones = tones *#wrap 31 +#wrap a.r +#wrap a.g +#wrap a.b
                }
            }
            let pixels = cast(s32, original.width * original.height)
            Swag.require(tones != previous, "the view reads what the case changes")
            previous = tones
            Swag.require(total <= pixels / 4, "the image keeps its surfaces")
        }
    }
}
