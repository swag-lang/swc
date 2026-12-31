#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

// Importing and exporting give back every block they allocate, however often they run. A process
// that opens documents all day would grow otherwise.

// Requires that `action` reaches a state where runs in a row keep no block.
//
// A worker thread keeps the blocks its context allocates the first time it needs them, and which run
// wakes a given worker is up to the scheduler. A block kept once starts the count again; an action
// that keeps a block each time it runs never gets there.
func requireNoKeptBlock(action: func||())
{
    func liveBlocks()->u64
    {
        let allocator = assume cast(*Swag.Allocator, Swag.getContext().allocator)
        return allocator.stats().countAlloc
    }

    const StableRuns = 4
    let maxRuns = 16 + 4 * Swag.workerCount()
    var live    = liveBlocks()
    var stable  = 0
    for _ in maxRuns
    {
        action()
        let now = liveBlocks()
        stable = now == live ? stable + 1 : 0
        live   = now
        if stable == StableRuns
        {
            return
        }
    }

    Swag.require(false, "each run keeps blocks")
}

// Names longer than a string stores in place, so that each copy of one takes a block.
const Stage = """
    #usda 1.0
    (
    "a comment that is long enough to need a block"
    defaultPrim = "TheRootOfTheWholeStage"
    metersPerUnit = 1
    customLayerData = { string aLongNameForAnEntry = "a long text that needs a block" }
    expressionVariables = { string aLongVariableName = "TheGivenPrototype" }
    relocates = { </TheRootOfTheWholeStage/TheFirstInstance/TheOriginalChild>: </TheRootOfTheWholeStage/TheFirstInstance/TheRelocatedChild> }
    )
    class "TheClassOfTheInstances" { custom string aPropertyOfTheClass = "a long text that needs a block" }
    def "TheGivenPrototype"
    {
    def Xform "TheOriginalChild"
    {
    custom string aLongCustomProperty = "a long text that needs a block"
    float3 xformOp:translate:theLongSuffix = (1, 2, 3)
    uniform token[] xformOpOrder = ["xformOp:translate:theLongSuffix"]
    }
    }
    def Material "TheGivenMaterialOfTheMesh"
    {
    token outputs:surface.connect = </TheGivenMaterialOfTheMesh/TheSurfaceShader.outputs:surface>
    def Shader "TheSurfaceShader"
    {
    uniform token info:id = "UsdPreviewSurface"
    color3f inputs:diffuseColor.connect = </TheGivenMaterialOfTheMesh/TheMissingTexture.outputs:rgb>
    float inputs:roughness = 0.25
    token outputs:surface
    }
    def Shader "TheMissingTexture"
    {
    uniform token info:id = "UsdUVTexture"
    asset inputs:file = @theMissingImageOfTheMaterial.png@
    float3 outputs:rgb
    }
    }
    def Xform "TheRootOfTheWholeStage" (
    variants = { string theLongSetOfVariants = "theChosenVariant" }
    prepend variantSets = "theLongSetOfVariants"
    )
    {
    def "TheFirstInstance" (
    "a comment that is long enough to need a block"
    prepend references = </TheGivenPrototype>
    prepend inherits = </TheClassOfTheInstances>
    prefixSubstitutions = { "TheLongLeftPrefix": "TheLongRightPrefix" }
    ) {}
    def Mesh "TheMeshOfTheStage" (prepend apiSchemas = ["MaterialBindingAPI"])
    {
    int[] faceVertexCounts = [3]
    int[] faceVertexIndices = [0, 1, 2]
    point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
    texCoord2f[] primvars:theLongTextureSet = [(0, 0), (1, 0), (0, 1)] (interpolation = "vertex")
    uniform token subdivisionScheme = "none"
    rel material:binding = </TheGivenMaterialOfTheMesh>
    }
    variantSet "theLongSetOfVariants" = {
    "theChosenVariant" { def Xform "TheChildOfTheVariant" {} }
    "theOtherVariantOfTheSet" { def Xform "TheOtherChild" {} }
    }
    }

    """

// Imports `bytes`, which make a scene.
func importScene(bytes: [..] const u8)->Scene
{
    var importer = Usd.Importer{}
    let reader: ISceneImporter = ref importer
    return expect reader.load(bytes, null, {})
}

// The three encodings, read back from what the writers made of a layer that uses long names.
#test
{
    var layer = expect Usd.readText(cast([..] const u8, Stage), "stage.usda")
    var text  = expect Usd.writeText(layer)
    var crate = expect Usd.writeCrate(layer)
    let given = importScene(crate.toSlice())
    Swag.require(given.nodes.count == importScene(text.toSlice()).nodes.count)
    Swag.require(given.nodes.count > 5)

    requireNoKeptBlock(func|ref text|() { discard importScene(text.toSlice()) })
    requireNoKeptBlock(func|ref crate|() { discard importScene(crate.toSlice()) })
    requireNoKeptBlock(func|ref layer|() { discard expect Usd.writeText(layer) })
    requireNoKeptBlock(func|ref layer|() { discard expect Usd.writeCrate(layer) })
}

// Every type of value a crate or a text can hold.
#test
{
    for name in ["alltypes.usdc", "arrayedit.usdc", "compressed05.usdc", "legacy.usdc", "constructs.usda", "types.usda"]
    {
        var bytes = expect File.readAllBytes(testFixturePath(name))
        requireNoKeptBlock(func|ref bytes, name|()
        {
            let layer = expect Usd.readLayer(bytes.toSlice(), name)
            Swag.require(not layer.prims.isEmpty())
        })
    }
}

// A scene with textures goes through the material and texture writers, and the package.
#test
{
    var scene = expect Scene.load(testFixturePath("materialmaps.gltf"))
    Swag.require(not scene.images.isEmpty())
    let directory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-usd-memory-%", Guid128.random()))
    expect Directory.create(directory)
    defer { discard catch Directory.delete(directory, recurse: true) }

    for name in ["maps.usda", "maps.usdc", "maps.usdz"]
    {
        let path = Path.combine(directory, name)
        requireNoKeptBlock(func|ref scene, path = path.toString()|() { expect Usd.save(scene, path) })
    }

    var package = expect Usd.encode(scene, .Package)
    requireNoKeptBlock(func|ref package|() { discard importScene(package.toSlice()) })
}

// Requires that importing the first part of `bytes`, whatever its length, keeps nothing.
func requireCutsKeepNothing(bytes: [..] const u8)
{
    for eighth in 1_u64 until 8
    {
        let part = bytes[0 until bytes.count * eighth / 8]
        requireNoKeptBlock(func|part|()
        {
            var importer = Usd.Importer{}
            let reader: ISceneImporter = ref importer
            discard catch reader.load(part, null, {})
        })
    }
}

// An import that fails gives back what it had read.
#test
{
    let layer = expect Usd.readText(cast([..] const u8, Stage), "stage.usda")
    let text  = expect Usd.writeText(layer)
    let crate = expect Usd.writeCrate(layer)
    requireCutsKeepNothing(cast([..] const u8, text.toSlice()))
    requireCutsKeepNothing(crate.toSlice())
}
