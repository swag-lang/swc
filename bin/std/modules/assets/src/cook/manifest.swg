#global public
#global namespace Cook

using Swag, Core

// One dependency a [[Assets.Cook.Manifest]] records.
struct ManifestDependency
{
    public
    {
        name:       String     // Asset depended on.
        key:        Key        // Its key when the result was cooked.
        discovered: bool       // Whether the cooker discovered it while cooking rather than declaring it.
    }
}

// What a cooked result was made from, written beside it by a [[Assets.Cook.Graph]].
//
// A manifest is stored under the source key of its result, which the recipe alone gives, so a
// later lookup finds it before it knows the final key. It serves two purposes: for a cooker that
// discovers dependencies while it cooks, it lists them, so that the next lookup computes the final
// key from their keys without cooking again; and it records the inputs and dependencies by name,
// so that the assets to cook again when a source changes are known without cooking
// ([[Assets.Cook.ReverseIndex]]).
struct Manifest
{
    public
    {
        asset:        String                          // Name of the asset cooked.
        cooker:       String                          // Name of its cooker.
        version:      u32                             // Version of its cooker.
        sourceKey:    Key                             // Key of the recipe: cooker, parameters, inputs and declared dependencies.
        key:          Key                             // Key of the result, with the dependencies discovered.
        inputs:       Array!{Input}                   // Source ranges read, in recipe order.
        dependencies: Array!{ManifestDependency}      // Declared dependencies in recipe order, then discovered ones in the order they were asked for.
    }
}

impl Manifest
{
    // Identifies a manifest file: "SWAGCMAN" read as a little-endian u64.
    const Magic = 0x4E414D4347415753_u64

    // Version of the layout of a manifest file.
    const Version = 1_u32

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
        for try reader.value!{u32}()
        {
            var input: Input
            input.path   = try readText(ref reader)
            input.offset = try reader.value!{u64}()
            input.size   = try reader.value!{u64}()
            result.inputs.add(input)
        }

        for try reader.value!{u32}()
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
