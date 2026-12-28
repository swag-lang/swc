#global private

using Core

func queueProxyBuild(gpu: IDevice, scene: *RayTracingScene, primitive: u32, sequence: u64)->AccelerationStructureHandle
{
    let positions: [9] f32 = [0, 0, 0, 1, 0, 0, 0, 1, 0]
    let indices: [3] u32 = [0, 1, 2]
    let positionBytes = Swag.makeSlice(cast([*] const u8, ref positions), #sizeof(positions))
    let indexBytes    = Swag.makeSlice(cast([*] const u8, ref indices), #sizeof(indices))
    let vertices = expect gpu.createBuffer({size: positionBytes.count, usage: .AccelerationInput}, positionBytes)
    let triangles = expect gpu.createBuffer({size: indexBytes.count, usage: .AccelerationInput}, indexBytes)
    let geometry: [1] AccelerationGeometry = [{vertexBuffer: vertices, vertexCount: 3, indexBuffer: triangles, indexCount: 3}]
    let handle = expect gpu.createAccelerationStructure({level: .Bottom, geometries: geometry})
    scene.proxyInputs[primitive] = {positions: vertices, indices: triangles, pending: handle, uploadSequence: sequence}
    scene.proxyBuilds.add({primitive: primitive, bottom: handle, positions: vertices, indices: triangles, triangles: 1})
    return handle
}

func awaitProxyBuilds(gpu: IDevice, scene: *RayTracingScene)
{
    Threading.waitUntil("the Vulkan proxy batch publishes", func|gpu, scene|()->bool
    {
        expect scene.publishBuiltProxies(gpu)
        return scene.proxyRecording == null
    })
}

// A ready native batch publishes while its predecessor's upload is pending.
// Replacing a primitive during recording publishes only its newest bottom level.
#[Swag.TestTag("integration.renderer.vulkan.proxylookahead")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery
    {
        reportSkippedCase()
        return
    }

    var scene: RayTracingScene
    defer scene.release(gpu)
    scene.bottoms.resize(3)
    scene.proxyInputs.resize(3)
    scene.proxyPace = {structureNs: 100, triangleNs: 1}
    let first   = queueProxyBuild(gpu, ref scene, 0, Swag.U64.Max)
    discard queueProxyBuild(gpu, ref scene, 1, 0)
    let third   = queueProxyBuild(gpu, ref scene, 2, 0)
    let budget  = StreamingFrameBudget{gpuNs: 1_000_000}

    expect scene.submitProxyBuilds(gpu, budget, null)
    Swag.require(scene.proxyBuilding.count == 2 and scene.proxyRecording != null)
    scene.withdraw(gpu, 1)
    let replacement = queueProxyBuild(gpu, ref scene, 1, 0)
    awaitProxyBuilds(gpu, ref scene)
    Swag.require(not scene.bottoms[0].isValid() and not scene.bottoms[1].isValid() and scene.bottoms[2] == third)
    Swag.require(scene.proxyInputs[1].pending == replacement)

    // The replacement can use the next batch without waiting for the older upload.
    expect scene.submitProxyBuilds(gpu, budget, null)
    Swag.require(scene.proxyBuilding.count == 1 and scene.proxyBuilding[0].bottom == replacement)
    awaitProxyBuilds(gpu, ref scene)
    Swag.require(scene.bottoms[1] == replacement and scene.proxyBuilds.count == 1)

    scene.proxyInputs[0].uploadSequence = 0
    expect scene.submitProxyBuilds(gpu, budget, null)
    awaitProxyBuilds(gpu, ref scene)
    Swag.require(scene.bottoms[0] == first and scene.proxyBuilds.isEmpty())
    Swag.require(device.stats().validationMessages == 0)
}
