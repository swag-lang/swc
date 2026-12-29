#global internal
#global namespace Viewers.Model.Unreal

using Core

// The worker hands these files to the view along with the scene. The view
// closes its streaming jobs before dropping them, including on cancellation.
#[Swag.NoCopy]
struct SceneFiles
{
    paths: Array!{String}
}

impl SceneFiles
{
    mtd opDrop()
    {
        for path in .paths
        {
            discard catch File.delete(path.toString())
        }
    }

    private func nextPath(extension: string)->String
    {
        let name = Format.toString("scope-unreal-%.%", Guid64.random(), extension)
        return Path.combine(Env.getSpecialDirectory(.Temp), name)
    }

    mtd storeImage(image: *const Pixel.Image, name: string)->Prism.ImageFile fail
    {
        try checkCancellation()
        let path = nextPath("qoi")
        let bytes = try image.encode(path)
        try checkCancellation()
        try File.writeAllBytesAtomic(path, bytes, replace: false)
        .paths.add(path)
        let info = try File.info(path)
        return {path: path, size: info.size, modified: info.lastWriteTime, name: String.from(name)}
    }

    mtd storeGeometry(primitive: *Prism.Primitive, scene: *const Prism.Scene) fail
    {
        try checkCancellation()
        if primitive.tangents.isEmpty() and primitive.material < scene.materials.count
        {
            let material = ref scene.materials[primitive.material]
            if material.readsTangentFrame()
            {
                discard primitive.generateTangents(material.tangentTexCoord())
            }
        }

        let path = nextPath("mesh")
        let file = try Prism.PrimitiveFile.saveStatic(path, primitive)
        .paths.add(path)
        deref primitive = Prism.Primitive{material: primitive.material, deferred: file, variants: #move primitive.variants}
    }
}
