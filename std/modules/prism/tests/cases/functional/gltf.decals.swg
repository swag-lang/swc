#global private

using Core, Core.Math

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
    renderer.measureImageDemand(ref world, [], Matrix4x4.createIdentity(), {0, 0, 2}, 32, 1024, 1)
    Swag.require(streaming.images[0].coverage > 0)
    streaming.projections[0].boxToWorld = Matrix4x4.createTranslation({10, 0, 0})
    streaming.resetDemand()
    renderer.measureImageDemand(ref world, [], Matrix4x4.createIdentity(), {0, 0, 2}, 32, 1024, 1)
    Swag.require(streaming.images[0].coverage == 0)
}

#test
{
    let scene = expect Scene.decode(#raw """
        {"asset":{"version":"2.0"},"extensionsUsed":["PRISM_decals","PRISM_lighting","KHR_lights_punctual"],
         "extensions":{"KHR_lights_punctual":{"lights":[{"type":"point","intensity":256}]},
                       "PRISM_lighting":{"sky":[2,3,4],"fog":{"density":0.001,"maxDistance":60},"scattering":[5],"indirect":[3],"rectangles":[{"light":0,"width":0.23,"height":0.27}]},
                       "PRISM_decals":{"decals":[
                         {"material":1,"matrix":[1,0,0,0,0,2,0,0,0,0,3,0,4,5,6,1]},
                         {"material":0,"matrix":[1,0,0,0,0,1,0,0,0,0,1,0,4,5,6,1]}]}},
         "materials":[{},{}],"nodes":[{"extensions":{"KHR_lights_punctual":{"light":0}}}]}
        """, "")
    Swag.require(scene.ignoredExtensions.isEmpty() and scene.environment.isValid())
    Swag.require(scene.nodes[0].light == 0 and scene.lights.count == 1 and scene.lights[0].kind == .Rect)
    Swag.require(Math.abs(scene.lights[0].intensity - 4122.383) < 0.01)
    Swag.require(scene.fog.density == 0.001 and scene.fog.maxDistance == 60 and scene.fog.noiseStrength == 0)
    Swag.require(RenderLight.from(scene.lights[0]).scatteringScale == 5)
    let traced = TracedLight.from(RenderLight.from(scene.lights[0]))
    Swag.require(Math.abs(traced.area - 0.0621) < 0.00001)
    Swag.require(Math.abs(traced.radiance.x - 256) < 0.001 and traced.indirectBias == 2)
    Swag.require(scene.decals.count == 2 and scene.decals[0].material == 1 and scene.decals[1].material == 0)
    Swag.require(scene.decals[0].boxToWorld.transformPoint({1, 1, 1}) == Vector3{5, 7, 9})

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    expect renderer.upload(ref scene)
    Swag.require(renderer.decalGrid.count > 0 and (renderer.materials[0].key & ShaderKey.DecalBit) != 0)
    var empty: Scene
    expect renderer.upload(ref empty)
    Swag.require(renderer.decalGrid.count == 0 and (renderer.materials[0].key & ShaderKey.DecalBit) == 0)
}

#test
{
    let scene = expect Scene.decode(#raw """
        {"asset":{"version":"2.0"},"extensions":{
         "KHR_lights_punctual":{"lights":[{"type":"point","intensity":80}]},
         "PRISM_lighting":{"rectangles":[{"light":0,"width":2,"height":4,"visibleFraction":0.25}]}}}
        """, "")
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
        #raw """{"PRISM_lighting":{"sky":[1,-1,1]}}""",
        #raw """{"PRISM_lighting":{"fog":{"density":-1}}}""",
        #raw """{"PRISM_lighting":{"scattering":[1]}}""",
        #raw """{"PRISM_lighting":{"indirect":[2]}}""",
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
