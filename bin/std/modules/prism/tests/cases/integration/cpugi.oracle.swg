#global private

using Core, Core.Math

// The probes and the screen-space lighting of the CPU device give the light of the Vulkan device,
// which is the oracle of the goldens: at the same settings and frame count the images agree to
// rounding. Run it on a software Vulkan driver such as lavapipe.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let vulkan = expect Prism.VulkanDevice.open({validation: false, shaderFallbacks: false})
    defer Memory.delete(vulkan)
    let cpu = expect openCpuTestDevice()
    defer closeCpuTestDevice(cpu)

    for item in [GiCase{fixture: "forge-mirror", golden: ""}, GiCase{fixture: "salon-cove", golden: ""},
                 GiCase{fixture: "relay-gold", golden: "", exposure: 6, environment: 0}]
    {
        let name = Format.toString("%.glb", item.fixture)
        let a    = expect renderGi(vulkan, name, 96, giCaseSettings(item, true), item.frames)
        let b    = expect renderGi(cpu, name, 96, giCaseSettings(item, true), item.frames)
        var sum  = 0_f64
        for y in 96_u32
        {
            for x in 96_u32
            {
                let p = a.pixelColor(x, y)
                let q = b.pixelColor(x, y)
                sum += Math.abs(cast(s32, p.r) - cast(s32, q.r)) + Math.abs(cast(s32, p.g) - cast(s32, q.g)) + Math.abs(cast(s32, p.b) - cast(s32, q.b))
            }
        }

        let mean = sum / (3.0 * 96 * 96)
        Console.println(Format.toString("% differs from the oracle by % levels", item.fixture, mean))
        Swag.check(mean < 0.5, "the CPU device and the Vulkan device disagree")
    }
}
