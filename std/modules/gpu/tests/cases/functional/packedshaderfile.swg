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

// A fresh packed file whose first readers are held at their permanent allocations.
private const RaceText = #run makeText(301)
private const Race = #run PackedShaderFile.pack(RaceText)

private struct RaceAllocator
{
    late backing: Swag.IAllocator
    late gate:    *Sync.Event
    allocations:  u32
    frees:        u32
    timeouts:     u32
}

impl Swag.IAllocator for RaceAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        if request.size == Race.size and request.callerLoc.fileName and Utf8.endsWith(request.callerLoc.fileName, "packedshaderfile.swg")
        {
            if Swag.atomicAdd(ref .allocations, 1) + 1 == 4
            {
                .gate.signal()
            }
            if not (expect .gate.waitFor(Time.Duration.fromSeconds(5)))
            {
                discard Swag.atomicAdd(ref .timeouts, 1)
            }
        }
        .backing.alloc(request)
    }

    mtd impl realloc(request: *Swag.AllocatorRequest) => .backing.realloc(request)

    mtd impl free(request: *Swag.AllocatorRequest)
    {
        if request.size == Race.size and request.callerLoc.fileName and Utf8.endsWith(request.callerLoc.fileName, "packedshaderfile.swg")
        {
            discard Swag.atomicAdd(ref .frees, 1)
        }
        .backing.free(request)
    }
}

// Competing first readers retain one permanent copy and release every losing allocation.
#test
{
    // Initialize the shared table with the process allocator, before installing the recorder.
    var seed: String
    Full.appendTo(ref seed)
    var gate: Sync.Event
    gate.init(manual: true)
    defer gate.release()
    var recorder = RaceAllocator{backing: unwrap Swag.getContext().defaultAllocator, gate: ref gate}
    let allocator: Swag.IAllocator = ref recorder
    var right: [4] bool
    var threads: [4] Threading.Thread
    for i in threads.count
    {
        expect threads[i].init(func|allocator, ref right, i|(_: *const Threading.Thread)
        {
            let context = Swag.getContext()
            let previous = context.defaultAllocator
            context.defaultAllocator = allocator
            defer context.defaultAllocator = previous
            var result: String
            Race.appendTo(ref result)
            right[i] = result == RaceText
        })
        expect threads[i].start()
    }
    for ref thread in threads
    {
        thread.wait()
    }
    Swag.require(recorder.timeouts == 0 and recorder.allocations == 4)
    Swag.require(recorder.frees == 3)
    for it in right
    {
        Swag.require(it)
    }
}
