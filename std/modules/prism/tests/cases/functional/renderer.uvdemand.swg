#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// UV2 matches UV0 even when UV1 repeats sixteen times. UV3 is a distinct four-repeat chart.
// Classic levels and packed pages retain the same densities, with zero for older absent fields.
#test
{
    let file = writeLevelsFile()
    defer catch File.delete(file.toString())
    var scene = textureDemandSquare()
    addImageFile(ref scene, file)
    let primitive = ref scene.meshes[0].primitives[0]

    let streams = GeometryStreams.build(primitive)
    let view = streams.view(primitive.indices.toSlice())
    let grid = ClusterGrid.of(view, 0)
    let head = geometryHead(primitive, streams)
    Swag.require(head.texelScales == [0.5_f32, 8, 0.5, 2])
    for hasExtraDensities in [false, true]
    {
        var saved = head
        if not hasExtraDensities
        {
            saved.texelScales[2] = 0
            saved.texelScales[3] = 0
        }

        var classic, packed: Array!{u8}
        encodeGeometry(ref classic, saved, view)
        ClusterPage.encode(ref packed, saved, view, [0_u32, 1, 2, 3], grid)
        let decoded = expect geometryOf(classic.toSlice())
        let page = expect ClusterPage.decode(packed.toSlice())
        Swag.require(decoded.head.texelScales == saved.texelScales and page.head.texelScales == saved.texelScales)
    }

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 512, height: 512})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))

    var demand = [0_f32, 0, 0, 0]
    for variant, set in [NoVariant, 0, 1, 2]
    {
        expect renderer.setVariant(ref scene, variant)
        expect renderer.render(ref world, camera, target, {})
        demand[set] = streamed(ref renderer, 0).demand
    }

    Swag.require(demand[0] > 0)
    Swag.require(Math.abs(demand[0] - demand[1] - 4) < 1e-4)
    Swag.require(Math.abs(demand[0] - demand[2]) < 1e-4)
    Swag.require(Math.abs(demand[0] - demand[3] - 2) < 1e-4)
}
