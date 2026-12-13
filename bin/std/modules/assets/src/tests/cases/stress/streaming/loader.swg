#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

// Thousands of requests with random priorities, dependencies, shared keys and cancellations, on
// the runtime pool: each one kept is delivered once with its data, each one released early never
// is, and every byte of staging returns.
#[Swag.TestTag("stress")]
#test
{
    const Count = 3000
    var content: Array!{u8}
    content.resize(4096)
    for i in content.count
    {
        content[i] = cast #wrap (u8, i * 7)
    }

    var source: Streaming.MemorySource
    source.add("blob", content.toSlice())
    var loader = Streaming.Loader.create({stagingBudget: 64 * 1024, maxReadsInFlight: 8})
    var random: Random.Generator
    random.seedU32(17)
    var requests:  Array!{Streaming.Request}
    var kept:      Array!{bool}
    var offsets:   Array!{u64}
    var delivered: Array!{u32}
    var handed:    Array!{Streaming.Request}
    let copy = func(context: *Streaming.DecodeContext) { context.output.add(context.input) }
    for i in Count
    {
        let offset = cast(u64, random.nextU32() % 4000)
        let size   = cast(u64, 1 + random.nextU32() % 96)
        var after: Array!{Streaming.Request}
        if i and random.nextU32() % 4 == 0
        {
            let other = random.nextU32() % cast(u32, i)
            if kept[other] and loader.state(requests[other]) != .Released
            {
                after.add(requests[other])
            }
        }

        let key = random.nextU32() % 8 == 0 ? cast(u64, 1 + offset * 1000 + size) : 0
        requests.add(loader.request({source: ref source, resource: "blob", offset: offset, size: size, key: key,
                                     priority: cast(f32, random.nextU32() % 100), after: after.toSlice(), decode: copy}))
        kept.add(true)
        offsets.add(offset)
        delivered.add(0)
        if random.nextU32() % 5 == 0
        {
            let target = random.nextU32() % cast(u32, i + 1)
            if kept[target]
            {
                loader.setPriority(requests[target], cast(f32, random.nextU32() % 100))
            }
        }

        if random.nextU32() % 6 == 0
        {
            let target = random.nextU32() % cast(u32, i + 1)
            if kept[target]
            {
                loader.release(requests[target])
                kept[target] = false
            }
        }

        if i % 64 == 0
        {
            consume(ref loader, ref handed, requests, kept, offsets, ref delivered, content.toSlice())
        }
    }

    while not loader.isIdle()
    {
        consume(ref loader, ref handed, requests, kept, offsets, ref delivered, content.toSlice())
        Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
    }

    consume(ref loader, ref handed, requests, kept, offsets, ref delivered, content.toSlice())
    for index in Count where kept[index]
    {
        Swag.require(delivered[index] == 1)
    }

    Swag.require(loader.stats().stagingBytes == 0 and loader.stats().completed > 0)
}

// Checks and releases every request the pump delivers, as an owner does each frame.
func consume(loader: *Streaming.Loader, handed: *Array!{Streaming.Request}, requests: Array!{Streaming.Request}, kept: Array!{bool}, offsets: Array!{u64}, delivered: *Array!{u32}, content: [..] const u8)
{
    handed.clear()
    loader.pump(handed)
    for request in handed
    {
        for candidate, index in requests where deref candidate == deref request
        {
            Swag.require(kept[index])
            delivered[index] += 1
            Swag.require(loader.state(request) == .Ready)
            Swag.require(loader.data(request)[0] == content[offsets[index]])
            loader.release(request)
        }
    }
}
