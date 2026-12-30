using Core

private func makeText(count: u32)->string
{
    var result: String
    for _ in count
    {
        result += "func shade()->F32x4 => [1, 0.5, 0.25, 1]\n"
    }

    let bytes = cast([*] u8, Memory.alloc(result.count))
    Memory.copy(bytes, result.toSlice().buffer, result.count)
    return Swag.makeString(bytes, result.count)
}

private const Text = #run makeText(20)
private const Full = #run PackedShaderFile.pack(Text)

// Read by the second test alone, for its threads to be the first ones.
private const Shared = #run PackedShaderFile.pack(makeText(300))

// A file of shaders is compressed in the program, and every stage reads the text it was made from.
#test
{
    const Short = #run PackedShaderFile.pack("x")
    const Empty = #run PackedShaderFile.pack("")
    Swag.require(Full.size == Text.count and Full.bytes.count < Text.count / 4)

    for _ in 2
    {
        var result = String.from("before ")
        Full.appendTo(ref result)
        Short.appendTo(ref result)
        Empty.appendTo(ref result)
        Swag.require(result == String.join("before ", Text, "x"))
    }

    // The stage lists its files after its own text.
    let stage: StageSource = {text: "head\n", files: [Short, Full, Short]}
    Swag.require(stage.wholeText() == String.join("head\nx", Text, "x"))
}

// Threads that read one file for the first time together all get its text.
#test
{
    let expected = makeText(300)
    var right: [16] bool
    parallel for |expected, ref right| i in right.count
    {
        var result: String
        Shared.appendTo(ref result)
        right[i] = result == expected
    }

    for it in right
    {
        Swag.require(it)
    }
}
