#global private

using Core, Core.Math

// Keep the room geometry and the three stops of the continuous camera walk in sync.
#test
{
    let depths = [3_f32, -5_f32, -13_f32]
    for name, index in ["probe-vestibule.glb", "probe-gallery.glb", "probe-terrace.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 45, 5, 5, 0, 528)
        var camera: OrbitCamera
        Swag.require(camera.fitScene(ref scene, 0))
        requireVector(camera.position(), {0, 1.45, depths[index]})
    }
}

#test
{
    let factors = [1_f32, 0.72_f32, 0_f32]
    for name, index in ["paper-screen.glb", "paper-lanterns.glb", "paper-lattice.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        Swag.require(scene.cameras.count == 1 and scene.materials.count == 8)
        Swag.require(scene.triangleCount() == (index == 1 ? 910 : 790))
        Swag.require(scene.materials[5].diffuseTransmission.factor == factors[index])
    }
}

#test
{
    let triangles = [10_u64, 14_u64, 18_u64, 20_u64, 144_u64]
    for name, index in ["gi-bleed.glb", "gi-divider.glb", "gi-open.glb", "gi-sealed.glb", "macro-maquette.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        Swag.require(scene.triangleCount() == triangles[index])
    }
}

// The studio changes only the side window. Keep the workbenches and framing fixed.
#test
{
    let openings = [5_f32, 2_f32, 0.45_f32]
    for name, index in ["studio-open.glb", "studio-shutters.glb", "studio-slit.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 48, 6, 6, 0, 564)
        Swag.require(scene.nodes[7].scale.z == openings[index])
        var camera: OrbitCamera
        Swag.require(camera.fitScene(ref scene, 0))
        requireVector(camera.position(), {0, 1.45, 5.45})
    }
}

// The same bulb moves from the open room to two concealed positions.
#test
{
    let positions = [Vector3{0, 3.2, 0}, Vector3{0, 3.2, -2.35}, Vector3{-3.4, 1.8, -1.7}]
    for name, index in ["workshop-tungsten.glb", "workshop-bounce.glb", "workshop-wall.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 54, 6, 6, 0, 624)
        Swag.require(scene.lights.count == 1 and scene.lights[0].kind == .Point)
        Swag.require(scene.lights[0].intensity == 36 and scene.nodes[52].light == 0)
        requireVector(scene.nodes[52].translation, positions[index])
    }
}

// The same inclined panel redirects the skylight or absorbs it in the dark control.
#test
{
    for name, index in ["periscope-silver.glb", "periscope-copper.glb", "periscope-black.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 54, 6, 6, 0, 636)
        Swag.require(scene.lights.count == 0 and scene.cameras.count == 1)
        Swag.require(scene.materials[5].metallic == (index == 2 ? 0 : 1))
        Swag.require(scene.materials[5].roughness == 0.045)
    }
}

// The skylight swaps two sheets at fixed heights. The control keeps just the lower pane.
#test
{
    for name, index in ["canopy-amberfirst.glb", "canopy-cyanfirst.glb", "canopy-single.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        let single = index == 2
        requireCounts(scene, single ? 96 : 97, single ? 5 : 6, single ? 5 : 6, 0, single ? 1130 : 1132)
        Swag.require(scene.nodes[94].mesh == (index == 1 ? 5 : 4))
        if not single
        {
            Swag.require(scene.nodes[95].mesh == (index == 1 ? 4 : 5))
        }

        for material, slot in scene.materials where slot >= 4
        {
            Swag.require(material.ior == 1 and material.transmission == 1 and material.roughness == 0)
        }
    }
}

// The pendant contains a closed filter. Its two faces bound a single volume.
#test
{
    for name in ["pendant-ruby.glb", "pendant-blue.glb", "pendant-white.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 90, 5, 5, 0, 1056)
        Swag.require(scene.lights.count == 1 and scene.lights[0].intensity == 26)
        let filter = ref scene.materials[4]
        Swag.require(filter.volume.thickness == 0.04 and filter.volume.attenuationDistance == Swag.F32.Inf)
        Swag.require(filter.ior == 1 and filter.transmission == 1 and filter.roughness == 0)
    }
}

// Two colored panes overlap completely in both orders, then only in the center.
#test
{
    for name in ["duo-amber.glb", "duo-blue.glb", "duo-split.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 117, 8, 8, 0, 1380)
        Swag.require(scene.cameras.count == 1 and scene.lights.count == 1)
        for i in 6 until 8
        {
            let pane = ref scene.materials[i]
            Swag.require(pane.ior == 1 and pane.transmission == 1 and pane.volume.thickness == 1)
            Swag.require(pane.volume.attenuationDistance == 0.08)
        }
    }
}

// The roof filter is a unit box scaled to 8 or 24 cm along the light path.
#test
{
    for name in ["dye-honey.glb", "dye-ocean.glb", "dye-dense.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 116, 7, 7, 0, 1368)
        Swag.require(scene.cameras.count == 1 and scene.lights.count == 1)
        Swag.require(scene.lights[0].kind == .Directional and scene.lights[0].intensity == 4)
        let pane = ref scene.materials[6]
        Swag.require(pane.ior == 1 and pane.transmission == 1 and pane.roughness == 0)
        Swag.require(pane.volume.thickness == 1 and pane.volume.attenuationDistance == 0.08)
    }
}

// Twelve roof slats vary the daylight reaching the gallery floor.
#test
{
    for name in ["sun-court.glb", "sun-louver.glb", "sun-blind.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 122, 6, 6, 0, 1440)
        Swag.require(scene.cameras.count == 1 and scene.lights.count == 1)
        Swag.require(scene.lights[0].kind == .Directional and scene.lights[0].intensity == 4)
    }
}

// Three track lights illuminate the same reliefs from wide, narrow and grazing angles.
#test
{
    let angles = [0.72_f32, 0.26, 0.55]
    for name, index in ["exhibit-wide.glb", "exhibit-tight.glb", "exhibit-grazing.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 91, 6, 6, 0, 1044)
        Swag.require(scene.cameras.count == 1 and scene.lights.count == 3)
        for i in 3
        {
            let light = ref scene.lights[i]
            Swag.require(light.kind == .Spot and light.intensity == 26)
            Swag.require(Math.isEqualEpsilon(light.outerConeAngle.radians, angles[index], 0.00001))
        }
    }
}

// The exposed area shrinks at constant flux, including the four edges of each panel.
#test
{
    let widths = [0.96_f32, 0.24, 0.06]
    for name, index in ["hall-broad.glb", "hall-small.glb", "hall-pin.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 94, 7, 7, 0, 1116)
        Swag.require(scene.cameras.count == 1 and scene.lights.count == 0)
        let w = widths[index]
        for i in 5 until 7
        {
            let power = scene.materials[i].emissiveStrength * w * (w + 0.008)
            Swag.require(power > 5.999 and power < 6.001)
        }
    }
}

// The inclined panels see only the diffuse ceiling lit by the uplights.
#test
{
    for name, index in ["uplink-silver.glb", "uplink-gold.glb", "uplink-dark.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 109, 8, 8, 0, 1176)
        Swag.require(scene.cameras.count == 1 and scene.lights.count == 10)
        Swag.require(scene.materials[5].metallic == (index == 2 ? 0 : 1))
        Swag.require(scene.materials[5].roughness == 0.06)
    }
}

// Four luminous boxes have a single sheet between the panel and the room.
#test
{
    for name, index in ["shade-warm.glb", "shade-cool.glb", "shade-black.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 114, 8, 8, 0, 1316)
        Swag.require(scene.cameras.count == 1 and scene.lights.count == 0)
        Swag.require(scene.materials[7].diffuseTransmission.factor == (index == 2 ? 0.0 : 0.86))
    }
}

// Two recessed strips illuminate the coves above the reflectors.
#test
{
    for name, index in ["relay-silver.glb", "relay-gold.glb", "relay-dark.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 109, 8, 8, 0, 1296)
        Swag.require(scene.cameras.count == 1 and scene.lights.count == 0)
        Swag.require(scene.materials[5].metallic == (index == 2 ? 0 : 1))
        Swag.require(scene.materials[5].roughness == 0.06)
        Swag.require(scene.materials[6].emissiveStrength == 28 and scene.materials[7].emissiveStrength == 28)
    }
}

// The panels redirect the two hidden strips into an otherwise unlit gallery.
#test
{
    for name, index in ["arcade-glow.glb", "arcade-gold.glb", "arcade-dark.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 99, 8, 8, 0, 1176)
        Swag.require(scene.cameras.count == 1 and scene.lights.count == 0)
        Swag.require(scene.materials[5].metallic == (index == 2 ? 0 : 1))
        Swag.require(scene.materials[5].roughness == 0.06)
        Swag.require(scene.materials[6].emissiveStrength == 5 and scene.materials[7].emissiveStrength == 5)
    }
}

// The same arcades stay visible at all three stops between the vestibule and the court.
#test
{
    let depths = [13.7_f32, 8.5_f32, 2.4_f32]
    for name, index in ["courtyard-atrium.glb", "courtyard-porch.glb", "courtyard-patio.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 126, 6, 6, 0, 1500)
        var camera: OrbitCamera
        Swag.require(camera.fitScene(ref scene, 0))
        requireVector(camera.position(), {0, 1.45, depths[index]})
    }
}

// The skylight and camera stay fixed while the two finishes change together.
#test
{
    let roughness = [0.09_f32, 0.48_f32, 0.77_f32]
    for name, index in ["forge-mirror.glb", "forge-satin.glb", "forge-matte.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 69, 6, 6, 0, 816)
        var camera: OrbitCamera
        Swag.require(camera.fitScene(ref scene, 0))
        requireVector(camera.position(), {0, 1.45, 4.2})
        for material in [4, 5]
        {
            Swag.require(scene.materials[material].roughness == roughness[index])
            Swag.require(scene.materials[material].metallic == (index == 2 ? 0_f32 : 1_f32))
        }
    }
}

// The salon has no punctual lights. Only the two emissive materials illuminate it.
#test
{
    let counts = [43_u64, 45_u64, 51_u64]
    let strengths = [3_f32, 4_f32, 12_f32]
    for name, index in ["salon-panels.glb", "salon-cove.glb", "salon-ribbons.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, counts[index], 7, 7, 0, (counts[index] - 1) * 12)
        Swag.require(scene.cameras.count == 1 and scene.lights.count == 0)
        Swag.require(scene.materials[5].emissiveStrength == strengths[index])
        Swag.require(scene.materials[6].emissiveStrength == strengths[index])
    }
}

// The depot camera and every mesh scale together across two orders of magnitude.
#test
{
    let scales = [0.1_f32, 1_f32, 10_f32]
    for name, index in ["depot-model.glb", "depot.glb", "depot-hangar.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        requireCounts(scene, 90, 5, 5, 0, 1068)
        var camera: OrbitCamera
        Swag.require(camera.fitScene(ref scene, 0))
        requireVector(camera.position(), Vector3{0, 1.45, 4.5} * scales[index])
        requireVector(scene.nodes[0].scale, Vector3{9, 0.2, 12} * scales[index])
    }
}

// The roof variants share the same camera. Five slats or a solid cover close the aperture.
#test
{
    let counts = [63_u64, 68_u64, 64_u64]
    for name, index in ["light-well-oculus.glb", "light-well-colonnade.glb", "light-well-blackout.glb"]
    {
        let scene = expect Scene.load(testFixturePath(name))
        let nodes = counts[index]
        requireCounts(scene, nodes, 5, 5, 0, (nodes - 1) * 12)
        var camera: OrbitCamera
        Swag.require(camera.fitScene(ref scene, 0))
        requireVector(camera.position(), {0, 1.45, 3.55})
    }
}

// The silk rooms share their geometry buffer. Only the closed one has the extra wall.
#test
{
    let triangles = [81400_u64, 81388_u64, 40044_u64, 46600_u64, 1499074_u64]
    for name, index in ["silk-dark.gltf", "silk-window.gltf", "chair-window.glb", "leather-window.glb", "chess-floor.glb"]
    {
        let path = testFixturePath(Format.toString("rendering/%", name))
        let scene = expect Scene.load(path, {deferImageFiles: true})
        Swag.require(scene.cameras.count == 1 and scene.triangleCount() == triangles[index])
    }
}

// The same masked leaves must transmit light from the back, the side and the sky.
#test
{
    for name, index in ["foliage-back.gltf", "foliage-side.gltf", "foliage-day.gltf"]
    {
        let scene = expect Scene.load(testFixturePath(Format.toString("rendering/%", name)))
        requireCounts(scene, index == 2 ? 17 : 18, 7, 6, 7, 68429)
        Swag.require(scene.lights.count == (index == 2 ? 0 : 1) and scene.cameras.count == 1)
        let leaves = ref scene.materials[1]
        Swag.require(leaves.doubleSided and leaves.alphaMode == .Mask)
        Swag.require(leaves.diffuseTransmission.factor == 0.1 and leaves.texture(.DiffuseTransmissionColor).isPresent())
    }
}

// The volume and iridescence comparison cameras travel with the meshes.
#test
{
    let triangles = [4126_u64, 13396_u64, 14349_u64, 32996_u64]
    for name, index in ["glass-candle.glb", "sunglasses.glb", "mosquito-amber.glb", "usd-shader-ball.glb"]
    {
        let scene = expect Scene.load(testFixturePath(Format.toString("rendering/%", name)), {deferImageFiles: true})
        Swag.require(scene.cameras.count == 1 and scene.triangleCount() == triangles[index])
    }
}

// The dish and lid use separate film maps. Keep the three comparison views with the original.
#test
{
    let scene = expect Scene.load(testFixturePath("rendering/olive-dish.glb"), {deferImageFiles: true})
    requireCounts(scene, 9, 4, 4, 11, 24448)
    Swag.require(scene.cameras.count == 4)
    for index in [0, 2]
    {
        let material = ref scene.materials[index]
        Swag.require(material.transmission == 1 and material.iridescence.factor == 1)
        Swag.require(material.iridescence.thicknessMinimum == 500 and material.iridescence.thicknessMaximum == 550)
        Swag.require(material.texture(.IridescenceThickness).isPresent())
    }
}

// All views and material controls must resolve the same external porcelain buffer.
#test
{
    let factors = [1_f32, 1_f32, 1_f32, 0_f32, 0.5_f32, 1_f32, 1_f32]
    for suffix, index in ["", "-high", "-side", "-opaque", "-half", "-constant", "-black"]
    {
        let path = testFixturePath(Format.toString("rendering/teacup%.gltf", suffix))
        let scene = expect Scene.load(path, {deferImageFiles: true})
        requireCounts(scene, 3, 2, 2, 6, 28184)
        for ref material in scene.materials
        {
            Swag.require(material.diffuseTransmission.factor == factors[index])
            Swag.require(material.texture(.DiffuseTransmission).isPresent() == (index != 3 and index != 5))
        }
    }
}
