using Core

// The sections of the packs Prism cooks ([[Prism.Streaming.Pack.Writer]]): one file format for
// everything it derives from source assets (std.prism.024).
enum CookedSection: u32
{
    Texture      = 1     // Levels of one texture, smallest first, in a format the device samples.
    MeshBuffers  = 2     // Levels of detail of one primitive, coarsest first, as vertex streams and indices.
    Environment  = 3     // Cubes and harmonics of one baked environment.
    BrdfTable    = 4     // The split-sum BRDF table of an environment baker.
    Hlod         = 5     // Static geometry of a regional HLOD block.
    MeshClusters = 6     // Cluster hierarchy of a dense primitive and the pages of its groups.
    Acceleration = 7     // Device-compatible structures for static ray queries.
}

// Version of the layout of the sections Prism writes in its packs; raise it whenever the content
// of a section changes, so that packs of the previous layout are not found.
const CookedLayout = 2_u32

// Returns the cooker of Prism named `name` ([[Prism.Cook.Cooker]]): its version is the layout of
// the sections, and every key of Prism also hashes [[buildIdentity]].
func cookerOf(name: string)->Cook.Cooker => {name: name, version: CookedLayout}

// Returns the build of the compiler that compiled Prism, whose code computes what it cooks: a
// parameter of every key of Prism, so that another build cooks again.
func buildIdentity()->String => Format.toString("swc %.%.%", #swcversion, #swcrevision, #swcbuildnum)

// Simplification and page packing use native floating-point code. Code generation
// policies can change rounded costs and the resulting geometry with the same compiler.
private struct GeometryCookCodegen
{
    modes:     [9] u32
    optimizer: Swag.Build.Optimizer
}

private const GeometryBackend = #run Swag.compiler().getBuildCfg()!.backend
private const GeometryCodegen = GeometryCookCodegen{
    modes: [cast(u32, GeometryBackend.optimLevel), cast(u32, GeometryBackend.vectorize), cast(u32, GeometryBackend.inlineMode),
            cast(u32, GeometryBackend.math.fma), cast(u32, GeometryBackend.math.noNaN), cast(u32, GeometryBackend.math.noInf),
            cast(u32, GeometryBackend.math.noSignedZero), cast(u32, GeometryBackend.math.unsafe), cast(u32, GeometryBackend.math.approxFunc)],
    optimizer: GeometryBackend.optimizer}

// The policy words are part of each geometry key, along with the compiler version.
func geometryCookCodegen()->[..] const u8
    => Swag.makeSlice(cast([*] const u8, ref GeometryCodegen), #sizeof(GeometryCookCodegen))

// Returns the payload of resource `name` of section `section` in the pack file `path`, empty when
// there is no such file, or when it is not a pack, was written by another cooker, under another
// key, without that resource, or is damaged.
func readCookedResource(path: string, cooker: Cook.Cooker, key: Cook.Key, section: CookedSection, name: string, cache: maybe *Cook.Cache = null, limit = Swag.U64.Max)->Array!{u8}
{
    var result: Array!{u8}
    let index = catch parseCookedIndex(path, cache)
    {
        return result
    }

    let resource = index.find(name)
    if index.producer != cooker.producer() or
       index.key != key.value64() or
       resource == Streaming.Pack.NoResource or
       index.resourceKind(resource) != cast(u32, section) or index.resourceSize(resource) > limit
    {
        return result
    }

    var files = Streaming.FileSource.create({threads: 1})
    var source: Streaming.Pack.Source
    let backing: Streaming.ISource = cache ? cache.packFiles(path, ref files) : ref files
    source.open(index, path, backing)
    return catch source.readResource(name) orelse Array!{u8}{}
}

func parseCookedIndex(path: string, cache: maybe *Cook.Cache)->Streaming.Pack.Index fail
{
    if cache
    {
        let prefix = try cache.readPackPrefix(path)
        return try Streaming.Pack.Index.parse(prefix.toSlice())
    }
    return try Streaming.Pack.Index.load(path)
}
