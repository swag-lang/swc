#global #[Swag.StrictSafety]
#global public
#global namespace Cook

using Swag, Core

// One dependency a [[Prism.Cook.Manifest]] records.
struct ManifestDependency
{
    public
    {
        name:       String     // Asset depended on.
        key:        Key        // Its key when the result was cooked.
        discovered: bool       // Whether the cooker discovered it while cooking rather than declaring it.
    }
}

// What a cooked result was made from, written beside it by a [[Prism.Cook.Graph]].
//
// The graph stores a manifest by source key and by the asset's name and input paths, so a
// lookup can find it before computing the final key. The manifest lists dependencies discovered
// by the cooker, letting future lookups compute the final key from their keys. It also records
// the source paths and asset names used to find which assets a source edit affects
// ([[Prism.Cook.ReverseIndex]]).
struct Manifest
{
    public
    {
        asset:        String            // Name of the asset cooked.
        cooker:       String            // Name of its cooker.
        version:      u32               // Version of its cooker.
        sourceKey:    Key               // Key of the recipe: cooker, parameters, inputs and declared dependencies.
        key:          Key               // Key of the result, with the dependencies discovered.
        inputs:       Array!{Input}     // Source ranges read, in recipe order.
        dependencies: Array!{ManifestDependency}     // Declared dependencies in recipe order, then discovered ones in the order they were asked for.
    }
}

impl Manifest
{
    // Identifies a manifest file: "SWAGCMAN" read as a little-endian u64.
    const Magic = 0x4E414D4347415753_u64

    // Version of the layout of a manifest file.
    const Version = 1_u32

    // An equal content key does not identify the files or named assets of another reader.
    internal mtd const matchesRecipe(asset: string, recipe: *const Recipe)->bool
    {
        if .asset != asset or .inputs.count != recipe.inputs.count or .dependencies.count < recipe.dependencies.count
        {
            return false
        }

        for ref input, index in .inputs
        {
            let expected = ref recipe.inputs[index]
            if input.path != expected.path or input.offset != expected.offset or input.size != expected.size
            {
                return false
            }
        }

        for ref dependency, index in .dependencies
        {
            if index < recipe.dependencies.count
            {
                if dependency.discovered or dependency.name != recipe.dependencies[index]
                {
                    return false
                }
            }
            else if not dependency.discovered
            {
                return false
            }
        }

        return true
    }

    // Returns the keys of the dependencies discovered while cooking, in order.
    mtd const discoveredKeys()->Array!{Key}
    {
        var result: #returntype
        for dependency in .dependencies where dependency.discovered
        {
            result.add(dependency.key)
        }

        return result
    }

    // Returns the bytes of the manifest file.
    mtd const encode()->Array!{u8}
    {
        var body: Array!{u8}
        appendText(ref body, .asset)
        appendText(ref body, .cooker)
        appendValue(ref body, .version)
        appendValue(ref body, .sourceKey)
        appendValue(ref body, .key)
        appendValue(ref body, cast(u32, .inputs.count))
        for input in .inputs
        {
            appendText(ref body, input.path)
            appendValue(ref body, input.offset)
            appendValue(ref body, input.size)
        }

        appendValue(ref body, cast(u32, .dependencies.count))
        for dependency in .dependencies
        {
            appendText(ref body, dependency.name)
            appendValue(ref body, dependency.key)
            appendValue(ref body, cast(u8, dependency.discovered ? 1 : 0))
        }

        var result: #returntype
        appendValue(ref result, Magic)
        appendValue(ref result, Version)
        appendValue(ref result, cast(u32, body.count))
        appendValue(ref result, Hash.xxHash64(body.toSlice()))
        result.add(body.toSlice())
        return result
    }

    // Parses a manifest file.
    //
    // Fails with [[Core.Errors.InvalidFormatError]] when `bytes` is not a whole manifest of this
    // version, or is damaged.
    func decode(bytes: [..] const u8)->Manifest fail
    {
        var head = ByteReader{bytes: bytes}
        if try head.value!{u64}() != Magic or try head.value!{u32}() != Version
        {
            fail Errors.InvalidFormatError{"the file is not a cook manifest"}
        }

        let size = try head.value!{u32}()
        let hash = try head.value!{u64}()
        let body = try head.take(size)
        if head.offset != bytes.count or Hash.xxHash64(body) != hash
        {
            fail Errors.InvalidFormatError{"the cook manifest is damaged"}
        }

        var reader = ByteReader{bytes: body}
        var result: #returntype
        result.asset     = try readText(ref reader)
        result.cooker    = try readText(ref reader)
        result.version   = try reader.value!{u32}()
        result.sourceKey = try reader.value!{Key}()
        result.key       = try reader.value!{Key}()
        for _ in try reader.value!{u32}()
        {
            var input: Input
            input.path   = try readText(ref reader)
            input.offset = try reader.value!{u64}()
            input.size   = try reader.value!{u64}()
            result.inputs.add(input)
        }

        for _ in try reader.value!{u32}()
        {
            var dependency: ManifestDependency
            dependency.name       = try readText(ref reader)
            dependency.key        = try reader.value!{Key}()
            dependency.discovered = try reader.value!{u8}() != 0
            result.dependencies.add(dependency)
        }

        return result
    }
}

private impl Manifest
{
    func appendText(bytes: *Array!{u8}, text: string)
    {
        appendValue(bytes, cast(u32, text.count))
        bytes.add(text)
    }

    func readText(reader: *ByteReader)->String fail
    {
        let size = try reader.value!{u32}()
        return String.from(cast(string, try reader.take(size)))
    }
}
