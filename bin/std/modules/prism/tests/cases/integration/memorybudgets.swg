#global private

using Core

const MiB = 1024 * 1024_u64

// Returns a unit cube with one material.
func budgetedCube()->Prism.Scene
{
    var result:    #returntype
    var primitive: Prism.Primitive
    for corner in 8
    {
        primitive.positions.add({(corner & 1) ? 0.5 : -0.5, (corner & 2) ? 0.5 : -0.5, (corner & 4) ? 0.5 : -0.5})
    }

    let faces: [36] u32 = [0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4,
                           2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5]
    primitive.indices.add(faces)
    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.materials.add(Prism.Material{baseColor: {0.8, 0.05, 0.05, 1}})
    result.nodes.add(Prism.Node{mesh: 0})
    result.roots.add(0)
    return result
}

// The Vulkan device reads the budget and usage of its heaps from the driver, which sees what the
// device allocates; a renderer sizes its streaming budgets from them, and a setter wins.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let before       = gpu.memoryStatus()
    Swag.require(device.memoryBudgets == before.measured)
    Swag.require(before.heapCount >= 1 and before.localSize() > 0 and before.localBudget() > 0)
    for heap in before.heaps[0 until before.heapCount]
    {
        Swag.require(heap.budget <= heap.size, "a heap has a budget larger than itself")
    }

    // Lavapipe and the drivers of current GPUs have the extension: the driver counts the memory
    // in use, the device's first allocations among it. Lavapipe counts the memory of the host,
    // without the pages a buffer has not touched yet, so the test does not weigh a buffer.
    if before.measured
    {
        Swag.require(before.localUsage() > 0)
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let report   = renderer.memoryReport()
    let derived  = StreamingBudgets.fromDevice(report.device, report.meshResident + report.imageResident)
    Swag.require(not report.meshBudgetSet and not report.imageBudgetSet)
    Swag.require(report.meshBudget == derived.mesh and report.imageBudget == derived.image)

    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    var scene = budgetedCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    renderer.setMeshMemoryBudget(48 * MiB)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    renderer.finishFrames()
    Swag.require(renderer.memoryReport().meshBudget == 48 * MiB and renderer.memoryReport().meshBudgetSet)
    Swag.require(renderer.memoryReport().imageBudget >= StreamingBudgets.MinImage)
}

// A view reports the memory of its device through its command, as a tool reads it.
#[Swag.TestTag("integration.renderer.vulkan.commands")]
#test
{
    let view = expect Prism.View.open(shaderFallbacks: false)
    defer Prism.View.close(view)
    var scene = budgetedCube()
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    view.setScene(#move scene)
    for 3
    {
        discard expect view.render(camera, 64, 48, {0, 0, 0, 1})
    }

    let provider = Prism.ViewCommands{view: view, camera: ref camera,
                                      cameraChanged: func|view, ref camera|()->Prism.CameraChange
                                      {
                                          return {frameRequest: view.request(camera, 64, 48, {0, 0, 0, 1})}
                                      }}
    var catalog: Commands.Catalog
    expect provider.register(ref catalog, "main", "Headless View")

    var report: Prism.ViewMemoryReport
    expect catalog.run("main",
                       Prism.ViewCommands.Memory.name,
                       receive: func|ref report|(value) fail
                       {
                           if value is Prism.ViewMemoryReport as result
                           {
                               report = deref result
                           }
                       })
    Swag.require(report.memory.device.heapCount >= 1 and report.memory.device.localBudget() > 0)
    Swag.require(report.memory.meshBudget >= StreamingBudgets.MinMesh and report.memory.imageBudget >= StreamingBudgets.MinImage)
    Swag.require(report.warnings.isEmpty(), "a cube exceeds a budget")

    var invalid: Swag.Error
    catch catalog.run("main", Prism.ViewCommands.Memory.name, ["--extra"]) into invalid
    Swag.require(invalid.value() != null)
    let json = expect Mcp.runTargetCommand(ref catalog, #raw """{"target":"main","name":"prism.view.memory"}""")
    Swag.require(Utf8.contains(json, "meshBudget") and Utf8.contains(json, "warnings"))
    Swag.require(Utf8.contains(json, "meshMissing") and Utf8.contains(json, "imageCoarse"))
}
