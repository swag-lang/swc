#global public

using Core, Core.Math

// What an overlay knows of the frame it draws into.
struct OverlayContext
{
    public
    {
        viewProjection:        Matrix4x4     // World to clip space, for row vectors.
        inverseViewProjection: Matrix4x4     // Clip to world space, for row vectors.
        eye:                   Vector3       // Camera position in world space.
        nearPlane:             f32           // Distance of the near clip plane from the camera.
        farPlane:              f32           // Distance of the far clip plane from the camera.
        exposure:              f32           // Exposure scale the scene color is stored with.
        width:                 u32           // Width of the scene color, in pixels.
        height:                u32           // Height of the scene color, in pixels.
    }
}

// Draws over the opaque scene into its linear HDR color, tested against its depth.
//
// Overlays are what a caller adds to a frame without the renderer knowing what they are: editor
// grids, gizmos, debug geometry. A [[Prism.Renderer]] records them after the forward pass, in the
// order given, into the same multisampled scene color and depth, which keep the scene drawn so
// far. Their colors go through the frame's exposure and tone mapping: multiply linear radiance by
// [[Prism.OverlayContext.exposure]] and write it premultiplied by alpha, which the output pass
// reads as coverage. A frame without overlays records no overlay pass.
//
// Every method runs on the thread that owns the device.
interface IRenderOverlay
{
    // Creates or updates what the overlay draws with, before each frame that draws it.
    //
    // Fails, failing the frame, when the device cannot create a resource.
    mtd prepare(device: IDevice) fail

    // Records the draws of the overlay into `commands`, inside a pass already begun.
    mtd record(context: *const OverlayContext, commands: *CommandList)

    // Releases what the overlay created on `device`.
    mtd release(device: IDevice)
}

// Records the caller's overlays into the scene color, keeping what the forward pass drew.
internal struct OverlayPass
{
    overlays: [..] const IRenderOverlay
    context:  OverlayContext
    color:    GraphResource
}

internal impl IRenderPass for OverlayPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList)
    {
        commands.resumePass(graph.target(.color))
        for overlay in .overlays
        {
            overlay.record(ref .context, commands)
        }

        commands.endPass()
    }
}
