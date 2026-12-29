#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

// Offset from exact pixel-center ties to compare hairline coverage consistently.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func scene(renderer: IRenderer)->Image => renderHairlines(renderer, false, 0.025)
    assertVulkanSceneParity(ref scene, "hairline.parity.aliased", HairlineWidth, HairlineHeight)
}

// An antialiased rule spreads over the same two rows or columns, in the same shares.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func scene(renderer: IRenderer)->Image => renderHairlines(renderer, true, 0.025)
    assertVulkanSceneParity(ref scene, "hairline.parity.antialiased", HairlineWidth, HairlineHeight)
}
