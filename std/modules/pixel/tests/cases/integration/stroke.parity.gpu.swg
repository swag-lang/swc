#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Swag, Core

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    func scene(renderer: IRenderer)->Image => renderStrokeParityScene(renderer, 0.25).convertedTo(.RGB8)
    assertVulkanSceneParity(ref scene, "render.parity.stroke.cpu-vulkan", 360, 168, {maxChannelDelta: 4})
}
