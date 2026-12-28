#global private

using Core

// One descriptor per field actually reached by this entry, after inlining and specialization.
// An indirect index needs conservative ordering even if it is uniform across a dispatch.
#test
{
    var work: DriverWorkspace
    work.add("resources.swg",
             """
             struct Push
             {
                 source, target, scratch, extra: u32
             }

             func read(at, descriptor: u32)->u32
             {
                 return Swag.Shader.readBuffer!{u32}(0, 2, descriptor)[at]
             }

             #[Swag.Shader.Compute(4)]
             func copy(push: Push)
             {
                 let i = Swag.Shader.globalInvocationId().x
                 Swag.Shader.buffer!{u32}(0, 2, push.target)[i] = read(i, push.source)
                 discard Swag.Shader.atomicAdd(ref Swag.Shader.buffer!{u32}(0, 2, push.scratch)[0], i)
             }

             #[Swag.Shader.Compute]
             func scatter(push: Push)
             {
                 Swag.Shader.buffer!{u32}(0, 2, push.target + push.extra)[0] = 4
             }

             #[Swag.Shader.Compute]
             func paint(push: Push)
             {
                 let image = Swag.Shader.image2D(0, 3, push.target, .Rgba16F)
                 let texel = Swag.Shader.load(image, [0, 0])
                 Swag.Shader.store(image, [1, 0], texel)
             }

             #main
             {
                 let known = Swag.shaderOf(copy)
                 Swag.require(known.hasResourceInfo and known.resources.count == 3)
                 var seen = 0_u32
                 for resource in known.resources
                 {
                     Swag.require(resource.set == 0 and resource.binding == 2 and resource.stride == 4)
                     switch resource.descriptorOffset
                     {
                     case #offsetof(Push.source):
                         Swag.require(resource.kind == .ReadBuffer and resource.access == .Read)
                         seen |= 1
                     case #offsetof(Push.target):
                         Swag.require(resource.kind == .Buffer and resource.access == .Write)
                         seen |= 2
                     case #offsetof(Push.scratch):
                         Swag.require(resource.access == (.Read | .Write | .Atomic))
                         seen |= 4
                     default:
                         Swag.require(false)
                     }
                 }

                 Swag.require(seen == 7)
                 let dynamic = Swag.shaderOf(scatter)
                 Swag.require(not dynamic.hasResourceInfo)
                 Swag.require(dynamic.resources.count == 1 and dynamic.resources[0].descriptorOffset == Swag.U32.Max)

                 let image = Swag.shaderOf(paint)
                 Swag.require(image.hasResourceInfo and image.resources.count == 1)
                 let texels = image.resources[0]
                 Swag.require(texels.kind == .Image and texels.format == .Rgba16F and texels.binding == 3)
                 Swag.require(texels.descriptorOffset == #offsetof(Push.target) and texels.access == (.Read | .Write))
             }
             """)
    let actual = work.run("run -f resources.swg")
    Swag.require(Utf8.contains(actual, "exit 0"), actual.toString())
}
