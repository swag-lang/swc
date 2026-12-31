#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// Builds deferred primitives from geometry stored in a form only their importer reads.
//
// An importer names the implementation in [[Prism.PrimitiveDecoder]], so the renderer reads the
// source file directly when it needs the geometry. The implementation has no instance behind it
// and must not read its own state. Streaming workers call it concurrently.
interface IPrimitiveDecoder
{
    // Builds the vertex arrays and the indices of a primitive from the bytes of its ranges, given
    // in the order of [[Prism.PrimitiveFile.ranges]], with the parameters its importer recorded.
    //
    // Fails when either input is malformed.
    mtd decodePrimitive(ranges: [..] const ([..] const u8), parameters: [..] const u8)->Primitive fail
}

// Optional cooperative cancellation for an [[Prism.IPrimitiveDecoder]] whose work
// can outlive a view. The streaming loader calls this entry when it owns a stop flag.
interface ICancellablePrimitiveDecoder
{
    // Produces the same geometry as [[Prism.IPrimitiveDecoder.decodePrimitive]].
    // Fail on malformed data or cancellation. The flag is borrowed for this call only.
    mtd decodeUntilCancelled(ranges: [..] const ([..] const u8), parameters: [..] const u8, cancelled: *const Swag.AtomicFlag)->Primitive fail
}

// Optional reduced decode for a static primitive stored in a single file range.
// The decoder must be stateless like [[Prism.IPrimitiveDecoder]]. The preview is never cached.
interface IPrimitivePreviewDecoder
{
    // Builds a coarse primitive with the original vertex layout. Keep at most one vertex
    // per cell of the bounding box divided into `side` cells per axis and at most four
    // triangles per cell overall. Fail on malformed data or if no surface survives.
    // Stop when `cancelled` is raised. The flag is valid only during the call.
    mtd decodePrimitivePreview(source, parameters: [..] const u8, bounds: Bounds, side: u32, cancelled: maybe *const Swag.AtomicFlag)->Primitive fail
}

// The vertex streams a decoder delivers. A renderer selects its shaders from them before it
// reads the geometry.
struct PrimitiveLayout
{
    public
    {
        texCoordSets: u32       // Number of texture coordinate sets, all filled.
        hasNormals:   bool
        hasTangents:  bool
        hasColors:    bool
    }
}

// How the geometry of a deferred primitive is decoded when its ranges follow no format Prism knows.
struct PrimitiveDecoder
{
    selection:    Gltf.DecoderSelection
    parameters:   Array!{u8}
    workingBytes: u64
    previewWorkingBytes: u64     // Workspace for a preview, or zero to reserve the full decode workspace.
}

impl PrimitiveDecoder
{
    // Largest number of texture coordinate sets of a primitive built by a decoder.
    const MaxTexCoordSets = 8_u32

    // Selects `T`, an implementation of [[Prism.IPrimitiveDecoder]].
    //
    // `parameters` is copied and passed to each decode. The name of `T`, `version` and
    // `parameters` identify the cooked geometry: change the nonzero `version` whenever the same
    // inputs produce another primitive. `workingBytes` is the memory a decode needs besides its
    // ranges and the primitive it returns, which the renderer reserves from its budget.
    // When [[Prism.IPrimitivePreviewDecoder]] uses a different workspace, pass its byte
    // count as `previewWorkingBytes`. Zero reserves the full workspace for previews too.
    func create!{T}(version: u64, parameters: [..] const u8 = [], workingBytes: u64 = 0, previewWorkingBytes: u64 = 0)->PrimitiveDecoder
    {
        #assert(Reflection.hasInterface(#typeof(T), IPrimitiveDecoder))
        Swag.assert(version != 0, "a primitive decoder needs a nonzero version")
        var result = PrimitiveDecoder{workingBytes: workingBytes, previewWorkingBytes: previewWorkingBytes}
        result.selection = {type: #typeof(T), version: version}
        result.parameters.add(parameters)
        return result
    }

    // Returns whether no decoder is selected.
    mtd const isEmpty()->bool => .selection.type == null
}

internal impl PrimitiveDecoder
{
    mtd const decode(ranges: [..] const ([..] const u8), cancelled: maybe *const Swag.AtomicFlag)->Primitive fail
    {
        if cancelled
        {
            if let worker = Swag.makeInterface(null, unwrap .selection.type, ICancellablePrimitiveDecoder)
            {
                return try worker.decodeUntilCancelled(ranges, .parameters.toSlice(), cancelled)
            }
        }

        let decoder = unwrap Swag.makeInterface(null, unwrap .selection.type, IPrimitiveDecoder)
        return try decoder.decodePrimitive(ranges, .parameters.toSlice())
    }

    mtd const identity(seed: u64)->u64 => .selection.identity(Hash.xxHash64(.parameters.toSlice(), seed))

    mtd const addTo(recipe: *Cook.Recipe)
    {
        if .isEmpty()
        {
            return
        }

        .selection.addTo(recipe, "external primitive decoder")
        recipe.addParameter("external primitive parameters", .parameters.toSlice())
    }
}
