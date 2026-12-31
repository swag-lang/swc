#global #[Swag.StrictSafety]
#global private

using Core

// Holds the layers of one scene, by path.
struct LayerSource
{
    layers: HashTable!{String, String}
}

impl LayerSource
{
    mtd addLayer(path, text: string)
    {
        .layers.add(path, String.join("#usda 1.0\n", text))
    }
}

impl Usd.IAssetSource for LayerSource
{
    mtd impl read(path: string)->Array!{u8} fail
    {
        let layer = .layers.tryFind(path)
        if not layer
        {
            fail Errors.FileNotFoundError{"no such file"}
        }

        var result: #returntype
        result.add(cast([..] const u8, layer.value.toString()))
        return result
    }
}

// Two clips of ten codes, one that lacks an attribute, and the layer that declares the attributes.
func createSource()->LayerSource
{
    var result: #returntype
    result.addLayer("base.usda", "def \"M\" {\n double x\n double q = 7\n def \"K\" {\n  double y = 3\n }\n}\n")
    result.addLayer("man.usda", "def \"M\" {\n double x\n double q\n def \"K\" {\n  double y = 42\n }\n}\n")
    result.addLayer("c1.usda", "def \"M\" {\n double x.timeSamples = { 0: 100, 5: 105, 10: 110 }\n}\n")
    result.addLayer("c2.usda", """

        def "M" {
        double x.timeSamples = { 0: 200, 5: 205, 10: 210 }
        def "K" {
        double y.timeSamples = { 0: 200, 10: 201 }
        }
        }

        """)
    for frame in 1 to 3
    {
        result.addLayer(Format.toString("t.00%.usda", frame), Format.toString("def \"M\" {\n double x.timeSamples = { %: %0 }\n}\n", frame, frame))
    }

    return result
}

func compose(source: *LayerSource, content: string)->Usd.Composition fail
{
    let text  = String.join("#usda 1.0\n", content)
    let layer = expect Usd.readLayer(cast([..] const u8, text.toString()), "root.usda")
    return try Usd.compose(layer, deref source, {maxPrims: 20000, maxValueBytes: 64 * 1024 * 1024})
}

// Composes `/A`, which refers to the declaring layer, with the clip set `clips`.
func composeClips(clips: string, content = "", head = "")->Usd.Composition
{
    var source = createSource()
    let text   = Format.toString("%def \"A\" (\n references = @base.usda@</M>\n clips = {\n  dictionary default = {\n%\n  }\n }\n) {\n%\n}\n", head, clips, content)
    return expect compose(ref source, text)
}

// Returns the samples of an attribute, as in `0:100 5:none`, with three decimals.
func samplesOf(stage: Usd.Composition, path, name: string)->String
{
    var result: #returntype
    let prim     = ref stage.layer.prims[stage.layer.findPrim(path)]
    let property = unwrap prim.property(name)
    let round    = func(number: f64)->f64 => Math.round(number * 1000) / 1000
    for time, index in property.samples.times
    {
        let value = ref property.samples.values[index]
        result += Format.toString(index ? " %:" : "%:", round(time))
        result += value.isValid() ? Format.toString("%", round(value.number(0))) : String.from("none")
    }

    return result
}

const TwoClips = """

    asset[] assetPaths = [@./c1.usda@, @./c2.usda@]
    string primPath = "/M"
    double2[] active = [(0, 0), (10, 1)]

    """

const Times = "double2[] times = [(0, 0), (10, 10), (10, 0), (20, 10)]\n"

// The clips follow each other, each one with its own time. OpenUSD 26.11 gives the same samples,
// with one just before the jump at 10.
#test
{
    let stage = composeClips(String.join(TwoClips, Times))
    Swag.require(stage.missing.isEmpty())
    Swag.require(samplesOf(stage, "/A", "x") == "0:100 5:105 10:110 10:200 15:205 20:210")
    Swag.require(samplesOf(stage, "/A/K", "y") == "0:none 10:none 10:200 20:201")
    Swag.require(samplesOf(stage, "/A", "q") == "")

    // Without times, the clips have those of the stage.
    let direct = composeClips(TwoClips)
    Swag.require(samplesOf(direct, "/A", "x") == "0:100 5:105 10:210")
}

// A manifest tells the attributes that the clips give, and what they are when a clip has none.
#test
{
    let stage = composeClips(String.join(TwoClips, Times, "asset manifestAssetPath = @./man.usda@\n"))
    Swag.require(samplesOf(stage, "/A/K", "y") == "0:42 10:42 10:200 20:201")
    Swag.require(samplesOf(stage, "/A", "q") == "0:none 10:none 10:none 20:none")
}

// The clips are weaker than the layer that names them, and stronger than its sublayers and what it
// refers to.
#test
{
    let local = composeClips(TwoClips, "double x = 5")
    Swag.require(samplesOf(local, "/A", "x") == "")

    var source = createSource()
    source.addLayer("sub.usda", "over \"A\" {\n double x = 5\n double q.timeSamples = { 0: 1 }\n}\n")
    let text  = Format.toString("(\n subLayers = [@sub.usda@]\n)\ndef \"A\" (\n references = @base.usda@</M>\n clips = {\n  dictionary default = {\n%  }\n }\n) {\n}\n", TwoClips)
    let below = expect compose(ref source, text)
    Swag.require(samplesOf(below, "/A", "x") == "0:100 5:105 10:210")
    Swag.require(samplesOf(below, "/A", "q") == "0:1")
}

// The offset of an arc moves the clips of the layer it leads to.
#test
{
    var source = createSource()
    source.addLayer("mid.usda", Format.toString("def \"A\" (\n references = @base.usda@</M>\n clips = {\n  dictionary default = {\n%\n%  }\n }\n) {\n}\n", TwoClips, Times))
    let stage = expect compose(ref source, "def \"Z\" (\n references = @mid.usda@</A> (offset = 10; scale = 2)\n) {\n}\n")
    Swag.require(samplesOf(stage, "/Z", "x") == "10:100 20:105 30:110 30:200 40:205 50:210")
    Swag.require(samplesOf(stage, "/Z/K", "y") == "10:none 30:none 30:200 50:201")
}

// A template names one clip for each time that has a file.
#test
{
    let clips = """

        string templateAssetPath = "./t.###.usda"
        double templateStartTime = 1
        double templateEndTime = 5
        double templateStride = 1
        string primPath = "/M"

        """
    let stage = composeClips(clips)
    Swag.require(samplesOf(stage, "/A", "x") == "1:10 2:20 3:30")
    let shifted = composeClips(String.join(clips, "double templateActiveOffset = 0.5\n"))
    Swag.require(samplesOf(shifted, "/A", "x") == "0.5:10 1:10 1.5:10 2:10 2.5:20 3:20 3.5:30")
}

// `clipSets` orders the sets of a layer, which come by name without it.
#test
{
    let sets = """

        def "A" (
        references = @base.usda@</M>
        clips = {
        dictionary a = {
        asset[] assetPaths = [@./c1.usda@]
        string primPath = "/M"
        double2[] active = [(0, 0)]
        }
        dictionary b = {
        asset[] assetPaths = [@./c2.usda@]
        string primPath = "/M"
        double2[] active = [(0, 0)]
        }
        }
        %
        ) {
        }

        """
    let orders: [4] string = ["", "prepend clipSets = [\"b\"]", "delete clipSets = [\"a\"]", "clipSets = []"]
    for order, index in orders
    {
        var source = createSource()
        let stage  = expect compose(ref source, Format.toString(sets, order))
        let expected: [4] string = ["0:100 5:105 10:110", "0:200 5:205 10:210", "0:200 5:205 10:210", ""]
        Swag.require(samplesOf(stage, "/A", "x") == expected[index])
    }
}

// The clips of an instance only reach the instance itself, as in OpenUSD, and not another one.
#test
{
    var source = createSource()
    let text   = Format.toString("def \"A\" (\n instanceable = true\n references = @base.usda@</M>\n clips = {\n  dictionary default = {\n%  }\n }\n) {\n}\ndef \"B\" (\n instanceable = true\n references = @base.usda@</M>\n) {\n}\n", TwoClips)
    let stage  = expect compose(ref source, text)
    Swag.require(samplesOf(stage, "/A", "x") == "0:100 5:105 10:210")
    Swag.require(samplesOf(stage, "/A/K", "y") == "")
    Swag.require(samplesOf(stage, "/B", "x") == "")
}

// A clip that loops starts over in the animation of the scene, whose times have 32 bits.
#test
{
    var source = createSource()
    source.addLayer("move.usda", "def \"M\" {\n double3 xformOp:translate.timeSamples = { 0: (0, 0, 0), 4: (4, 0, 0) }\n}\n")
    let content = """

        (
        metersPerUnit = 1
        upAxis = "Y"
        timeCodesPerSecond = 24
        )
        def Xform "A" (
        clips = {
        dictionary default = {
        asset[] assetPaths = [@./move.usda@]
        string primPath = "/M"
        double2[] active = [(0, 0)]
        double2[] times = [(1000, 0), (1004, 4), (1004, 0), (1008, 4)]
        }
        }
        ) {
        double3 xformOp:translate
        uniform token[] xformOpOrder = ["xformOp:translate"]
        }

        """
    let assets: Usd.IAssetSource = ref source
    let stage   = expect compose(ref source, content)
    let scene   = expect Usd.buildScene(stage.layer, assets, {})
    Swag.require(scene.animations.count == 1)
    let sampler = ref scene.animations[0].samplers[0]
    Swag.require(sampler.components == 3)
    var places: String
    for index in sampler.times.count
    {
        places += Format.toString("% ", Math.round(sampler.values[index * 3]))
        Swag.require(index == 0 or sampler.times[index] > sampler.times[index - 1])
    }

    Swag.require(places == "0 0 4 0 4 ")
}

// Clips that are not valid are named and leave the attributes alone.
#test
{
    let named    = """

        asset[] assetPaths = [@./c1.usda@]
        string primPath = "/M"

        """
    let template = "string primPath = \"/M\"\ndouble templateStartTime = 1\n"
    let cases: [12] String = [
        String.from(named),
        String.join(named, "double2[] active = [(0, 7)]\n"),
        String.join(named, "double2[] active = [(0, -1)]\n"),
        String.join(named, "double2[] active = [(0, 0.5)]\n"),
        String.join(named, "double2[] active = [(0, nan)]\n"),
        String.join(named, "double2[] active = [(0, 0), (0, 0)]\n"),
        String.join(named, "string active = \"0\"\n"),
        String.join(named, "double2[] active = [(0, 0)]\ndouble2[] times = [(0, 0), (0, 1), (0, 2)]\n"),
        String.from("asset[] assetPaths = [@./c1.usda@]\ndouble2[] active = [(0, 0)]\n"),
        String.join(template, "string templateAssetPath = \"t.###.usda\"\ndouble templateEndTime = 1e300\ndouble templateStride = 1\n"),
        String.join(template, "string templateAssetPath = \"t.###.usda\"\ndouble templateEndTime = 3\ndouble templateStride = 0\n"),
        String.join(template, "string templateAssetPath = \"t.usda\"\ndouble templateEndTime = 3\ndouble templateStride = 1\n")]
    for ref clips in cases
    {
        let stage = composeClips((deref clips).toString())
        Swag.require(not stage.missing.isEmpty())
        Swag.require(samplesOf(stage, "/A", "x") == "")
    }
}

// Many jumps over many samples, on many prims, end at a limit.
#test
{
    var samples: String
    var times:   String
    for index in 2000
    {
        samples += Format.toString("%: %, ", index, index)
        times   += Format.toString("(%, 0), (%, 2000), ", index, index + 1)
    }

    var source = createSource()
    var clip   = String.from("def \"M\" {\n")
    var content: String
    for index in 200
    {
        clip    += Format.toString("double a%.timeSamples = { % }\n", index, samples)
        content += Format.toString("double a%\n", index)
    }

    clip += "}\n"
    source.addLayer("big.usda", clip)
    source.addLayer("decl.usda", Format.toString("def \"M\" {\n%}\n", content))
    let text      = Format.toString("def \"A\" (\n references = @decl.usda@</M>\n clips = {\n  dictionary default = {\nasset[] assetPaths = [@big.usda@]\nstring primPath = \"/M\"\ndouble2[] active = [(0, 0)]\ndouble2[] times = [%]\n  }\n }\n) {\n}\n", times)
    var isRefused = false
    discard catch compose(ref source, text) as error
    {
        isRefused = error is Errors.OverflowError
    }

    Swag.require(isRefused)
}
