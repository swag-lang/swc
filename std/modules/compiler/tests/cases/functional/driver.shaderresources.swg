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
             func trace(push: Push)
             {
                 var ray: Swag.Shader.RayQuery
                 Swag.Shader.startRay(ref ray, cast(u64, push.source), .None, 1, [0, 0, 0], 0, [0, 0, 1], 10)
                 let hit = Swag.Shader.nextCandidate(ref ray)
                 Swag.Shader.buffer!{u32}(0, 2, push.target + push.extra)[0] = hit ? 1_u32 : 0
             }

             #[Swag.Shader.Compute]
             func paint(push: Push)
             {
                 let image = Swag.Shader.image2D(0, 3, push.target, .Rgba16F)
                 let texel = Swag.Shader.load(image, [0, 0])
                 Swag.Shader.store(image, [1, 0], texel)
             }

             // The same descriptor offset and format alone cannot distinguish incompatible storage views.
             #[Swag.Shader.Compute]
             func choose(push: Push)
             {
                 if push.extra == 0
                 {
                     let layers = Swag.Shader.image2DArray(0, 3, push.target, .Rgba16F)
                     Swag.Shader.store(layers, [0, 0, 0], [1, 0, 0, 1])
                 }
                 else
                 {
                     let volume = Swag.Shader.image3D(0, 3, push.target, .Rgba16F)
                     Swag.Shader.store(volume, [0, 0, 0], [0, 1, 0, 1])
                 }
             }

             #main
             {
                 let known = Swag.shaderOf(copy)
                 Swag.require(known.hasResourceInfo and known.hasResourceTableInfo and known.resources.count == 3)
                 var seen = 0_u32
                 for resource in known.resources
                 {
                     Swag.require(resource.set == 0 and resource.binding == 2 and resource.stride == 4)
                     Swag.require(resource.dimension == .Unknown)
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
                 Swag.require(not dynamic.hasResourceInfo and dynamic.hasResourceTableInfo)
                 Swag.require(dynamic.resources.count == 1 and dynamic.resources[0].descriptorOffset == Swag.U32.Max)
                 let query = Swag.Shader.of(trace)
                 Swag.require(not query.hasResourceInfo and not query.hasResourceTableInfo)
                 Swag.require(query.resources.count == 1 and query.resources[0].descriptorOffset == Swag.U32.Max)

                 let image = Swag.shaderOf(paint)
                 Swag.require(image.hasResourceInfo and image.resources.count == 1)
                 let texels = image.resources[0]
                 Swag.require(texels.kind == .Image and texels.format == .Rgba16F and texels.binding == 3)
                 Swag.require(texels.descriptorOffset == #offsetof(Push.target) and texels.access == (.Read | .Write))
                 Swag.require(texels.dimension == .Image2D)

                 let mixed = Swag.Shader.of(choose)
                 Swag.require(mixed.hasResourceInfo and mixed.resources.count == 2)
                 var layers, volume: bool
                 for resource in mixed.resources
                 {
                     Swag.require(resource.kind == .Image and resource.format == .Rgba16F and resource.access == .Write)
                     Swag.require(resource.binding == 3 and resource.descriptorOffset == #offsetof(Push.target))
                     layers = layers or resource.dimension == .Image2DArray
                     volume = volume or resource.dimension == .Image3D
                 }

                 Swag.require(layers and volume)
                 let manual = Swag.Shader.Resource{kind: .Image, access: .Read}
                 Swag.require(manual.dimension == .Unknown)
                 Swag.require(#sizeof(Swag.Shader.Resource) == 24 and #offsetof(Swag.Shader.Resource.dimension) == 22)
             }
             """)
    let actual = work.run("run -f resources.swg")
    Swag.require(Utf8.contains(actual, "exit 0"), actual.toString())
}
