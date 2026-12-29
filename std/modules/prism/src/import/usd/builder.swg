#global namespace Usd

using Core, Core.Math

// Reads the files a USD document refers to, by paths relative to the directory of the document.
//
// A path inside a package reads `model.usdz[textures/wood.png]`. For a document that is itself a
// package, the paths of its own members have no brackets.
interface IAssetSource
{
    // Returns the bytes of the file `path`. Fails when it is missing, outside the directory the
    // source serves, or beyond the byte budget of the import.
    mtd read(path: string)->Array!{u8} fail
}

// Lets composition read once a file that several paths name.
interface IAssetNaming
{
    // Returns the path that stands for the file `path` names, or `path` when it names none.
    mtd resolveName(path: string)->String
}

// The material of a gprim or a subset, and the primvars its textures read.
struct BoundMaterial
{
    material:          u32 = NoMaterial            // Index in `Scene.materials`.
    variants:          Array!{VariantMaterial}     // Materials that replace it, `NoMaterial` for none.
    texCoordNames:     Array!{String}              // Primvar of each texture coordinate set, without `primvars:`: `TextureRef.texCoord` indexes it.
    readsDisplayColor: bool     // Whether the material multiplies its base color by `displayColor`, so the vertices carry it.
}

// Marks a prim that no node of the scene stands for.
const NoNode = Swag.U32.Max

// State shared by the parts of the USD importer while they build one scene from a composed stage.
struct SceneBuilder
{
    stage:         *const Layer     // Composed stage: no arcs left, asset paths already resolved for `source`.
    source:        IAssetSource     // Reads textures.
    options:       ImportOptions
    variants:      [..] const MaterialVariant = []     // Other looks of the stage, indexed like `Scene.variants`.
    scene:         Scene
    primNodes:     Array!{u32}        // First scene node of each prim of the stage, `NoNode` when it has none.
    nodePrims:     Array!{u32}        // Prim each scene node stands for, or `NoPrim`. A prim of a prototype has one node per instance.
    timeScale:     f64 = 1.0 / 24     // Seconds per time code.
    metersPerUnit: f64 = 0.01         // Meters of a scene unit; the default is the one of OpenUSD.
    timeStart:     f64                // Time code of the first second, where unanimated properties are read.

    // Prims from the root down to the one being built, itself included. An instance stands in the
    // place of its prototype, so inherited bindings and primvars are found on the way up.
    primStack: Array!{u32}

    animation: PropertyAnimation     // Channels of the lights, cameras and materials read so far.

    wideChildren: HashTable!{ChildKey, u32}     // Children of the prims that have too many to scan.

    vertexCount: u64     // Vertices built so far, held under `ImportOptions.maxVertices`.
    indexCount:  u64     // Indices built so far, held under `ImportOptions.maxIndices`.
}

impl SceneBuilder
{
    // Returns the seconds of time code `code` in the animation of the scene.
    mtd const seconds(code: f64)->f32 => cast(f32, (code - .timeStart) * .timeScale)

    // Indexes the children of the prims that have many: a stage can hold thousands of siblings,
    // and each path to one of them would otherwise be a search through all of them.
    mtd indexChildren()
    {
        for ref prim, index in .stage.prims where prim.children.count > ScannedChildren
        {
            for child in prim.children
            {
                let key = ChildKey{cast(u32, index), .stage.prims[child].name.toString()}
                .wideChildren.add(key, child, updateValue: false)
            }
        }
    }

    // Returns the prim at the absolute path `path`, or `NoPrim`. A path through an instance
    // reaches the prim of its prototype.
    mtd const findPrim(path: string)->u32
    {
        if path.count == 0 or path[0] != '/'
        {
            return NoPrim
        }

        var current = 0_u32
        var start   = 1_u64
        while start < path.count
        {
            var end = start
            while end < path.count and path[end] != '/'
            {
                end += 1
            }

            var next     = NoPrim
            let children = .childrenOf(current)
            if children.count > ScannedChildren
            {
                let prototype = .stage.prims[current].prototype
                let owner     = prototype < .stage.prims.count ? prototype : current
                next = .wideChildren.getOrDefault(ChildKey{owner, path[start until end]}, NoPrim)
            }
            else
            {
                for child in children where .stage.prims[child].name == path[start until end]
                {
                    next = child
                    break
                }
            }

            if next == NoPrim
            {
                return NoPrim
            }

            current = next
            start   = end + 1
        }

        return current
    }

    // Returns the children of `prim`, those of its prototype for an instance.
    mtd const childrenOf(prim: u32)->[..] const u32
    {
        let prototype = .stage.prims[prim].prototype
        return .stage.prims[prototype < .stage.prims.count ? prototype : prim].children.toSlice()
    }

    // Returns the name a scene element takes from `prim`: its display name when it has one.
    mtd const nameOf(prim: u32)->String
    {
        let element = ref .stage.prims[prim]
        if let display = element.field("displayName") where display.text().count > 0
        {
            return display.text()
        }

        return element.name
    }

    // Lists once in `Scene.ignoredExtensions` a feature of the stage that the scene cannot hold.
    mtd ignore(feature: string)
        where ends .scene.ignoredExtensions
    {
        .scene.noteIgnored(feature)
    }
}
