#global #[Swag.StrictSafety]
#global private

using Core

// Budget admission accounts for another view's banks and for the live buffers of the
// view being resized. The previous bank still has its original reprojection extent.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Budget = 32_u64 * 1024 * 1024
    let device = openTestDevice({validation: true, shaderFallbacks: false, memoryBudget: Budget})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var first, second: EmissiveLighting
    defer first.release(gpu)
    defer second.release(gpu)

    Swag.require(expect first.prepare(gpu, 448, 336))
    first.current = 1
    Swag.require(expect first.prepare(gpu, 448, 336))
    Swag.require(first.history[0].size == [448, 336] and first.history[1].size == [448, 336])
    let retained = first.buffers()

    var scene: RayScene
    for _ in 2
    {
        Swag.require(expect second.prepare(gpu, 64, 48))
        second.advance(ref scene, {}, {})
    }

    let before   = device.stats()
    let previous = second.history[second.current].surfaces.buffer
    Swag.require(expect second.prepare(gpu, 512, 384))
    second.advance(ref scene, {}, {})
    let size = second.history[second.current].size
    let reprojection = second.passes[0].constants.previousSize
    Swag.require(size[0] > 64 and size[0] < 512 and size[1] > 48 and size[1] < 384)
    Swag.require(reprojection[0] == 64 and reprojection[1] == 48)
    Swag.require(second.history[1 - second.current].surfaces.buffer == previous)
    Swag.require(second.frame == 3 and first.buffers() == retained)

    Swag.require(expect second.prepare(gpu, 512, 384))
    second.advance(ref scene, {}, {})
    let resized = second.history[second.current].size
    let after   = device.stats()
    Console.printf("emissive budgets: % bytes before resize, grids % × % and % × %, % bytes peak\n",
                   before.allocatedBytes, size[0], size[1], resized[0], resized[1], after.peakAllocatedBytes)
    Swag.require(resized[0] > 64 and resized[0] < 512 and resized[1] > 48 and resized[1] < 384)
    Swag.require(after.peakAllocatedBytes <= Budget)
    Swag.require(after.stateMismatches == 0 and after.validationMessages == 0)
}
