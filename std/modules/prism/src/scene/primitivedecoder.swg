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
    func create!{T}(version: u64, parameters: [..] const u8 = [], workingBytes: u64 = 0)->PrimitiveDecoder
    {
        #assert(Reflection.hasInterface(#typeof(T), IPrimitiveDecoder))
        Swag.assert(version != 0, "a primitive decoder needs a nonzero version")
        var result = PrimitiveDecoder{workingBytes: workingBytes}
        result.selection = {type: #typeof(T), version: version}
        result.parameters.add(parameters)
        return result
    }

    // Returns whether no decoder is selected.
    mtd const isEmpty()->bool => .selection.type == null
}

internal impl PrimitiveDecoder
{
    mtd const decode(ranges: [..] const ([..] const u8))->Primitive fail
    {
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
