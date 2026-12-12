using Core

// The sections of the packs Prism cooks ([[Core.Streaming.PackWriter]]): one file format for
// everything it derives from source assets (std.prism.024).
enum CookedSection: u32
{
    Texture     = 1     // Levels of one texture, smallest first, in a format the device samples.
    MeshBuffers = 2     // Levels of detail of one primitive, coarsest first, as vertex streams and indices.
    Environment = 3     // Cubes and harmonics of one baked environment.
    BrdfTable   = 4     // The split-sum BRDF table of an environment baker.
}

// Version of the layout of the sections Prism writes in its packs; raise it whenever the content
// of a section changes, so that packs of the previous layout read as absent.
const CookedLayout = 1_u32

// Returns the identity of Prism as the producer of a pack: the layout of its sections and the
// build of the compiler that compiled it, whose code computed the content.
func cookedProducer()->u64
{
    let identity = Format.toString("prism cooked layout % swc %.%.%", CookedLayout, #swcversion, #swcrevision, #swcbuildnum)
    return Hash.xxHash64(identity)
}

// Returns the payload of resource `name` of section `section` in the pack file `path`, empty when
// there is no such file, or when it is not a pack, was written by another producer or format
// version, under another key, without that resource, or is damaged.
func readCookedResource(path: string, key: u64, section: CookedSection, name: string)->Array!{u8}
{
    var result: Array!{u8}
    if not File.exists(path)
    {
        return result
    }

    let index = catch Streaming.PackIndex.load(path)
    {
        return result
    }

    let resource = index.find(name)
    if index.producer != cookedProducer() or index.key != key or resource == Streaming.Pack.NoResource or
       index.resourceKind(resource) != cast(u32, section)
    {
        return result
    }

    var files  = Streaming.FileSource.create({threads: 1})
    var source: Streaming.PackSource
    source.open(index, path, ref files)
    return catch source.readResource(name) orelse Array!{u8}{}
}
