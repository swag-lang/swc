#global namespace SoftGpuTests

using Swag, Core

// Parses every SPIR-V module of a directory that a script generated from the real Prism shaders
// (`tests/fixtures/spirv/prism-all.py`), and reports the modules that are rejected.
//
// The directory comes from the environment variable `SOFTGPU_PRISM_SPV`. The test does nothing
// when the variable is not set, so a normal run never needs the generated set.
#test
{
    let directory = Env.variable("SOFTGPU_PRISM_SPV")
    if directory.length == 0
    {
        return
    }

    var paths = expect Directory.enumerateFilePaths(directory.toString())
    var names: Array!{String}
    for path in paths
    {
        if Path.hasExtension(path.toString(), ".spv")
        {
            names.add(path)
        }
    }

    names.sort(func||(a, b) => Latin1.compare(cast([..] const u8, a.toString()), cast([..] const u8, b.toString())))
    var parsed   = 0
    var rejected = 0
    for path in names
    {
        let bytes = expect File.readAllBytes(path.toString())
        var words: Array!{u32}
        words.resize(bytes.count / 4)
        Memory.copy(words.storage(), bytes.storage(), bytes.count)
        let message = parseFailure(words.toSlice())
        if message.length == 0
        {
            parsed += 1
        }
        else
        {
            rejected += 1
            Console.println(Format.toString("REJECTED % : %", Path.fileName(path.toString()), message))
        }
    }

    Console.println(Format.toString("prism shaders: % parsed, % rejected", parsed, rejected))
}
