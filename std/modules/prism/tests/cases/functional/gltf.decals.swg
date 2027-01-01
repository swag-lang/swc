#global private

using Core, Core.Math

// A caster of one face that the world places with both windings cannot share a GPU bucket.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    renderer.meshFirst.add(0)
    renderer.meshFirst.add(3)
    for index in 3
    {
        renderer.cullPrimitives.add(true)
        renderer.primitives.add({material: cast(u32, index)})
        renderer.materials.add({})
    }

    renderer.materials[0].castsNoShadow = true
    var culling: ShadowCulling
    culling.mixed.resize(3)
    culling.mixed[1] = true
    culling.refreshEligibility(ref renderer)
    Swag.require(not culling.primitives[0] and not culling.primitives[1] and culling.primitives[2])
    Swag.require(not culling.meshes[0])
}

// Source size changes shadow visibility without changing intensity or spot distribution.
#test
{
    var scene = expect Scene.decode(#raw """
        {"asset":{"version":"2.0"},"extensions":{"PRISM_lighting":{"sourceRadii":[0.03,0]},
         "KHR_lights_punctual":{"lights":[{"type":"spot","intensity":8,"spot":{}},{"type":"point"}]}}}
        """, "")
    Swag.require(scene.lights[0].kind == .Spot and scene.lights[0].radius == 0.03)
    Swag.require(scene.lights[0].intensity == 8 and scene.lights[1].radius == 0)
}

// Looking through an authored camera composes its exposure with scene metering.
#test
{
    var scene = expect Scene.decode(#raw """
        {"asset":{"version":"2.0"},"cameras":[{"type":"perspective","perspective":{"yfov":1,"znear":0.1},
         "extensions":{"PRISM_lighting":{"compensation":-2,"exposureLimits":[7.5,10]}}}],"nodes":[{"camera":0}]}
        """, "")
    var view: View
    view.wake.init()
    view.settings.autoExposure.enabled = true
    view.sceneMetering = {enabled: true, compensation: 1}
    var eye: OrbitCamera
    Swag.require(eye.fitScene(ref scene, 0))
    Swag.require(view.request(eye, 16, 16, {}) > 0)
    let auto = view.wanted.settings.autoExposure
    Swag.require(auto.compensation == -1 and auto.minEv100 == 7.5 and auto.maxEv100 == 10)
    eye.fit({})
    Swag.require(view.request(eye, 16, 16, {}) > 0)
    Swag.require(view.wanted.settings.autoExposure.compensation == 1)
}

// Compose the scene grade afresh for every request and meter only with automatic exposure.
#test
{
    var view: View
    view.wake.init()
    view.settings.autoExposure = {enabled: true, compensation: 0.5, colorGain: {2, 1, 1}}
    view.sceneMetering = {enabled: true, minEv100: 2, maxEv100: 9, compensation: -1, colorGain: {0.5, 1, 2}}
    for _ in 2
    {
        let serial = view.request({}, 16, 16, {})
        let auto = view.wanted.settings.autoExposure
        Swag.require(serial > 0 and auto.minEv100 == 2 and auto.maxEv100 == 9)
        Swag.require(auto.compensation == -0.5 and auto.colorGain == Vector3{1, 1, 2})
    }

    view.settings.autoExposure.enabled = false
    Swag.require(view.request({}, 16, 16, {}) > 0)
    let manual = view.wanted.settings.autoExposure
    Swag.require(manual.compensation == 0.5 and manual.minEv100 == -4)
    Swag.require(manual.colorGain == Vector3{1, 1, 2})
    view.settings.autoExposure.enabled = true
    view.sceneMetering = {}
    Swag.require(view.request({}, 16, 16, {}) > 0)
    Swag.require(view.wanted.settings.autoExposure.minEv100 == -4)
}

// Blend by distance from the camera to the box, with later volumes taking priority.
#test
{
    var scene = expect Scene.decode(#raw """
        {"asset":{"version":"2.0"},"extensions":{"PRISM_lighting":{"meteringVolumes":[
          {"min":[-1,-1,-1],"max":[1,1,1],"blend":2,"exposure":[0,10,2],"saturation":0.5},
          {"min":[0,-1,-1],"max":[1,1,1],"exposure":[1,9,3]}]}}}
        """, "")
    var view: View
    view.wake.init()
    view.sceneVolumes = #move scene.meteringVolumes
    var camera: OrbitCamera
    let offset = camera.position()
    for x, index in [4_f32, 2, -0.5, 0.5, 4]
    {
        camera.target = Vector3{x, 0, 0} - offset
        Swag.require(view.request(camera, 16, 16, {}) > 0)
        let expected = [0_f32, 1, 2, 3, 0]
        Swag.require(view.wanted.settings.autoExposure.compensation == expected[index])
        if index == 1
        {
            Swag.require(view.wanted.settings.autoExposure.saturation == 0.75)
        }
    }
}

// An authored manual camera fixes the exposure until the host leaves that camera.
#test
{
    var view: View
    view.wake.init()
    view.settings.autoExposure.enabled = true
    view.settings.exposure.scale = 0.5
    var camera = OrbitCamera{metering: {fixed: true, minEv100: 1, compensation: 2}}
    Swag.require(view.request(camera, 16, 16, {}) > 0)
    Swag.require(not view.wanted.settings.autoExposure.enabled)
    Swag.require(Math.abs(view.wanted.settings.exposure.scale - 1 / 1.2) < 1e-5)

    view.settings.mode = .Neutral
    Swag.require(view.request(camera, 16, 16, {}) > 0)
    Swag.require(view.wanted.settings.exposure.scale == 0.5)

    view.settings.mode = .Lit
    camera.metering = {}
    Swag.require(view.request(camera, 16, 16, {}) > 0)
    Swag.require(view.wanted.settings.autoExposure.enabled and view.wanted.settings.exposure.scale == 0.5)

    view.settings.autoExposure.maxEv100 = 10
    camera.metering = {minEv100: 6, rangeWeights: {0.5, 0}}
    Swag.require(view.request(camera, 16, 16, {}) > 0)
    Swag.require(view.wanted.settings.autoExposure.minEv100 == 1 and view.wanted.settings.autoExposure.maxEv100 == 10)
}

// An emissive fixture can be visible without duplicating a separate light source.
#test
{
    var scene = expect Scene.decode(#raw """
        {"asset":{"version":"2.0"},"extensions":{"PRISM_lighting":{"visibleEmissionOnly":[0],"shadowless":[0,1]}},
         "materials":[{"emissiveFactor":[1,1,1]},{"alphaMode":"BLEND"},{"alphaMode":"BLEND"}]}
        """, "")
    Swag.require(scene.materials[0].visibleEmissionOnly and scene.materials[0].emissive == Vector3{1, 1, 1})
    Swag.require(scene.materials[0].alphaMode == .Opaque and castsNoShadow(ref scene.materials[0]))
    Swag.require(castsNoShadow(ref scene.materials[1]) and not filtersLight(ref scene.materials[1]))
    Swag.require(not castsNoShadow(ref scene.materials[2]) and filtersLight(ref scene.materials[2]))

    var lamps = texturedSquares(2, {})
    lamps.materials[0] = scene.materials[0]
    lamps.materials[1] = Material{emissive: {1, 1, 1}}
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    renderer.settings.emissiveLights = true
    expect renderer.upload(ref lamps)
    Swag.require(renderer.rayScene.materials[0].emission == Vector3{1, 1, 1})
    Swag.require(renderer.rayScene.emission[0].isEmpty() and renderer.rayScene.emission[1].count == 2)
}

// A projected texture has no draw of its own to request its streamed mips.
#test
{
    var scene = texturedSquares(1, {})
    scene.images.resize(1)
    scene.decals.add(Decal{boxToWorld: Matrix4x4.createIdentity(), material: 0})
    var device: RecordingDevice
    var streaming: ImageStreaming
    var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {enabled: false}})
    streaming.images.add(StreamedImage{stage: .Header})
    streaming.active.add(0)
    streaming.describeScene(ref scene)
    renderer.imageStreaming = ref streaming
    defer renderer.imageStreaming = null
    var world: RenderWorld
    streaming.resetDemand()
    renderer.measureImageDemand(ref world, [], [], Matrix4x4.createIdentity(), {0, 0, 2}, 32, 1024, 1)
    Swag.require(streaming.images[0].coverage > 0)
    streaming.projections[0].boxToWorld = Matrix4x4.createTranslation({10, 0, 0})
    streaming.resetDemand()
    renderer.measureImageDemand(ref world, [], [], Matrix4x4.createIdentity(), {0, 0, 2}, 32, 1024, 1)
    Swag.require(streaming.images[0].coverage == 0)
}

#test
{
    let scene = expect Scene.decode(#raw """
        {"asset":{"version":"2.0"},"extensionsUsed":["PRISM_decals","PRISM_lighting","KHR_lights_punctual"],
         "extensions":{"KHR_lights_punctual":{"lights":[{"type":"point","intensity":256}]},
                       "PRISM_lighting":{"exposure":[1,12,-0.5],"colorGain":[0.8,1,1.2],"sky":[2,3,4],"fog":{"density":0.001,"maxDistance":60},"scattering":[5],"indirect":[3],"rectangles":[{"light":0,"width":0.23,"height":0.27}]},
                       "PRISM_decals":{"decals":[
                         {"material":1,"facing":0.5,"matrix":[1,0,0,0,0,2,0,0,0,0,3,0,4,5,6,1]},
                         {"material":0,"matrix":[1,0,0,0,0,1,0,0,0,0,1,0,4,5,6,1]}]}},
         "materials":[{},{}],"nodes":[{"extensions":{"KHR_lights_punctual":{"light":0}}}]}
        """, "")
    Swag.require(scene.ignoredExtensions.isEmpty() and scene.environment.isValid())
    Swag.require(scene.nodes[0].light == 0 and scene.lights.count == 1 and scene.lights[0].kind == .Rect)
    Swag.require(Math.abs(scene.lights[0].intensity - 4122.383) < 0.01)
    Swag.require(scene.metering.enabled and scene.metering.minEv100 == 1 and scene.metering.maxEv100 == 12)
    Swag.require(scene.metering.compensation == -0.5 and scene.metering.colorGain == Vector3{0.8, 1, 1.2})
    Swag.require(scene.fog.density == 0.001 and scene.fog.maxDistance == 60 and scene.fog.noiseStrength == 0)
    Swag.require(RenderLight.from(scene.lights[0]).scatteringScale == 5)
    let traced = TracedLight.from(RenderLight.from(scene.lights[0]))
    Swag.require(Math.abs(traced.area - 0.0621) < 0.00001)
    Swag.require(Math.abs(traced.radiance.x - 256) < 0.001 and traced.indirectBias == 2)
    Swag.require(scene.decals.count == 2 and scene.decals[0].material == 1 and scene.decals[1].material == 0)
    Swag.require(scene.decals[0].facing == 0.5 and scene.decals[1].facing == 0)
    Swag.require(scene.decals[0].boxToWorld.transformPoint({1, 1, 1}) == Vector3{5, 7, 9})

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    expect renderer.upload(ref scene)
    Swag.require(renderer.decalGrid.count > 0 and (renderer.materials[0].key & ShaderKey.SurfaceLayersBit) != 0)
    var empty: Scene
    expect renderer.upload(ref empty)
    Swag.require(renderer.decalGrid.count == 0 and (renderer.materials[0].key & ShaderKey.SurfaceLayersBit) == 0)
}

// Two distant projectors must not allocate a dense grid across the empty world.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    var scene: Scene
    scene.materials.add(Material{})
    for distance in [-1000.0_f32, 1000.0_f32]
    {
        var box = Matrix4x4.createScale({1, 1, 1})
        box.m[3, 0] = distance
        box.m[3, 1] = distance
        box.m[3, 2] = distance
        scene.decals.add(Decal{boxToWorld: box, material: 0})
    }

    expect renderer.upload(ref scene)
    let records = Shading.DecalGridHeaderRows + 4 * scene.decals.count
    Swag.require(renderer.decalGrid.count >= records + scene.decals.count)
    Swag.require(renderer.decalGrid.count <= records + 256 * (scene.decals.count + 1))
}

// Five projectors fit in one cell and two packed index rows. One byte less cannot hold the table.
#test
{
    const Rows = Shading.DecalGridHeaderRows + 1 + 4 * 5 + 2
    const Bytes = Rows * #sizeof(Vector4)
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    var scene: Scene
    scene.materials.add(Material{})
    for _ in 5
    {
        scene.decals.add({boxToWorld: Matrix4x4.createIdentity(), material: 0})
    }

    device.featureSet.maxStorageBufferBytes = Bytes
    expect renderer.uploadDecals(ref scene)
    let buffer = renderer.decalGrid.buffer
    Swag.require(renderer.decalGrid.count == Rows)
    let table = cast([*] const u32, device.contents[buffer.id - 1].storage())
    const First = Shading.DecalGridHeaderRows + 1
    let start   = table[Shading.DecalGridHeaderRows * 4]
    let end     = table[Shading.DecalGridHeaderRows * 4 + 1]
    Swag.require(end - start == 5)
    for i in 5
    {
        Swag.require(table[start + i] == First + 4 * i)
    }

    device.featureSet.maxStorageBufferBytes = Bytes - 1
    let resources = device.kinds.count
    let writes    = device.bufferWrites.count
    requireError(try renderer.uploadDecals(ref scene), Errors.BadParameterError)
    Swag.require(device.kinds.count == resources and device.bufferWrites.count == writes)
    Swag.require(renderer.decalGrid.buffer == buffer)
}

#test
{
    let scene = expect Scene.decode(#raw """
        {"asset":{"version":"2.0"},"extensions":{
         "KHR_lights_punctual":{"lights":[{"type":"point","intensity":80}]},
         "PRISM_lighting":{"rectangles":[{"light":0,"width":2,"height":4,"visibleFraction":0.25}]}}}
        """, "")
    Swag.require(not scene.metering.enabled)
    Swag.require(scene.lights[0].intensity == 2.5)
    let traced = TracedLight.from(RenderLight.from(scene.lights[0]))
    Swag.require(traced.area == 8 and traced.radiance.x == 20)
}

#test
{
    let invalid = [
        #raw """{"KHR_lights_punctual":{"lights":[{"type":"point"}]},"PRISM_lighting":{"rectangles":[{"light":0,"width":1,"height":1,"visibleFraction":1.1}]}}""",
        #raw """{"PRISM_decals":{"decals":[{"material":0,"matrix":[1,2]}]}}""",
        #raw """{"PRISM_decals":{"decals":[{"material":0,"matrix":[0,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]}]}}""",
        #raw """{"PRISM_decals":{"decals":[{"material":1,"matrix":[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]}]}}""",
        #raw """{"PRISM_decals":{"decals":[{"material":0,"facing":1.1,"matrix":[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]}]}}""",
        #raw """{"PRISM_lighting":{"saturation":-1}}""",
        #raw """{"PRISM_lighting":{"meteringVolumes":[{"min":[0,1,0],"max":[0,0,0]}]}}""",
        #raw """{"PRISM_lighting":{"meteringVolumes":[{"min":[0,0,0],"max":[1,1,1],"blend":-1}]}}""",
        #raw """{"PRISM_lighting":{"visibleEmissionOnly":[1]}}""",
        #raw """{"PRISM_lighting":{"shadowless":[1]}}""",
        #raw """{"PRISM_lighting":{"exposure":[4,2,0]}}""",
        #raw """{"PRISM_lighting":{"exposure":[1,2]}}""",
        #raw """{"PRISM_lighting":{"exposure":[1,2,99]}}""",
        #raw """{"PRISM_lighting":{"colorGain":[1,0,1]}}""",
        #raw """{"PRISM_lighting":{"sky":[1,-1,1]}}""",
        #raw """{"PRISM_lighting":{"fog":{"density":-1}}}""",
        #raw """{"PRISM_lighting":{"scattering":[1]}}""",
        #raw """{"PRISM_lighting":{"indirect":[2]}}""",
        #raw """{"PRISM_lighting":{"sourceRadii":[1]}}""",
        #raw """{"PRISM_lighting":{"frontFaceShadow":[1]}}""",
        #raw """{"PRISM_lighting":{"filmCurve":[0,0.5,0.3]}}""",
        #raw """{"PRISM_lighting":{"shadows":[1,2,3]}}""",
        #raw """{"PRISM_lighting":{"colorPower":[1,-1,1]}}""",
        #raw """{"PRISM_lighting":{"localContrast":[1,1,0]}}""",
        #raw """{"KHR_lights_punctual":{"lights":[{"type":"point"}]},"PRISM_lighting":{"sourceRadii":[-1]}}""",
        #raw """{"KHR_lights_punctual":{"lights":[{"type":"directional"}]},"PRISM_lighting":{"sourceRadii":[1]}}""",
        #raw """{"KHR_lights_punctual":{"lights":[{"type":"spot"}]},"PRISM_lighting":{"indirect":[-1]}}""",
        #raw """{"PRISM_lighting":{"rectangles":[{"light":0,"width":1,"height":1}]}}""",
        #raw """{"KHR_lights_punctual":{"lights":[{"type":"point"}]},"PRISM_lighting":{"rectangles":[{"light":0,"width":0,"height":1}]}}"""
    ]
    for entry in invalid
    {
        let json = Format.toString(#raw """{"asset":{"version":"2.0"},"materials":[{}],"extensions":%}""", entry)
        requireError(try Scene.decode(json, ""), Errors.InvalidFormatError)
    }
}
