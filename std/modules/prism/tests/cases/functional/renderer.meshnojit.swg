#global private

using Core

// The runtime has no worker at compile time. All streaming mesh cook entries
// must refuse the job instead of executing it on the caller.
#test
{
    if not Swag.jit()
    {
        return
    }

    var context: Streaming.DecodeContext
    var cache: Cook.Cache
    var source: EagerMeshCook
    let file = PrimitiveFile{}
    let cook = MeshCook{}
    requireError(try source.publish(ref context, cook, ref cache), Errors.UnsupportedFormatError)
    requireError(try decodeCookedMesh(ref context, ref file, cook, ref cache), Errors.UnsupportedFormatError)
    requireError(try decodeMeshPreview(ref context, ref file, true, 3), Errors.UnsupportedFormatError)
}
