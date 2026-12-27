#global public
#global namespace Cook

using Swag, Core

// What one cooked result is made from: its cooker, the parameters that change its output, the
// byte ranges of source files it reads, and the other cooks it depends on.
//
// The key of the result ([[Prism.Cook.Recipe.sourceKey]]) hashes the cooker and its version, the
// parameters, the content digest of every input in order, never its path, and the key of every
// dependency in order. Parameters are labelled values: the target format, the capabilities of a
// device that change the output, a flag of the cooker. Dependencies are named: in a
// [[Prism.Cook.Graph]], each name is another asset, cooked first, whose key enters this one.
struct Recipe
{
    public
    {
        cooker:       Cooker             // What cooks the result, by name and version.
        inputs:       Array!{Input}      // Source ranges read, in order.
        parameters:   Array!{u8}         // Labelled values, as [[Prism.Cook.Recipe.addParameter]] wrote them.
        // Estimated peak working bytes, excluding inputs already held by the caller. Zero runs
        // the cooker alone under the cache budget. Admission never enters the content key.
        workingBytes: u64
        dependencies: Array!{String}     // Names of the assets of a graph this cook depends on, known before it cooks.
    }
}

impl Recipe
{
    // Creates an empty recipe of `cooker`.
    func create(cooker: Cooker)->Recipe => {cooker: cooker}

    // Adds the byte range of `path` from `offset`, of `size` bytes or to the end of the file.
    mtd addInput(path: string, offset: u64 = 0, size: u64 = Swag.U64.Max)
        where ends .inputs
    {
        .inputs.add(Input{path, offset, size})
    }

    // Adds the parameter `value` under `label`.
    mtd addParameter(label: string, value: [..] const u8)
    {
        let sizes: [2] u64 = [label.count, value.count]
        .parameters.add(Swag.makeSlice(cast([*] const u8, sizes.buffer), #sizeof(sizes)))
        .parameters.add(label)
        .parameters.add(value)
    }

    // Adds the number `value` as the parameter `label`.
    mtd addNumber(label: string, value: u64)
    {
        let bytes: [1] u64 = [Math.nativeToLittleEndian(value)]
        .addParameter(label, Swag.makeSlice(cast([*] const u8, bytes.buffer), #sizeof(bytes)))
    }

    // Adds the asset `name` of a graph as a dependency.
    mtd addDependency(name: string)
        where ends .dependencies
    {
        .dependencies.add(name)
    }

    // Returns the key of the result given the digest of each input and the key of each
    // dependency, in order.
    //
    // For a cooker that discovers more dependencies while it cooks, this is the source key: the
    // key of the result also hashes the keys of what it discovered
    // ([[Prism.Cook.Recipe.finalKey]]).
    mtd const sourceKey(digests: [..] const Hash.Md5.Digest, dependencyKeys: [..] const Key)->Key
    {
        Swag.assert(digests.count == .inputs.count and dependencyKeys.count == .dependencies.count)
        var builder = KeyBuilder.create(.cooker)
        builder.add("parameters", .parameters.toSlice())
        for digest in digests
        {
            builder.addContent("input", digest)
        }

        for key in dependencyKeys
        {
            builder.addKey("dependency", key)
        }

        return builder.finish()
    }

    // Returns the final key of a result from its source key and its discovered dependencies.
    //
    // `discovered` holds the keys of the dependencies the cook discovered; the result is `source`
    // itself when it discovered none.
    mtd const finalKey(source: Key, discovered: [..] const Key)->Key
    {
        if discovered.count == 0
        {
            return source
        }

        var builder = KeyBuilder.create(.cooker)
        builder.addKey("source", source)
        for key in discovered
        {
            builder.addKey("discovered", key)
        }

        return builder.finish()
    }
}
