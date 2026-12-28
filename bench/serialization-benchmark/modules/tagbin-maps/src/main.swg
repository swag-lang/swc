using Core

const EntryCount = 1_000_u64
const Rounds     = 7
const Iterations = 20
const TypeIdText = "b84e8b99-7f6d-4c91-989c-d4e95e580001"

func median(samples: *Array!{u64})->u64
{
    samples.sort()
    return samples[samples.count / 2]
}

func buildRoot(mixed: bool)->Serialization.Value fail
{
    let typeId = expect Guid128.parse(TypeIdText)
    var map    = Serialization.Value.map()
    for index in EntryCount
    {
        var key: Serialization.Value
        if mixed
        {
            switch index % 4
            {
            case 0:
                key = expect Serialization.Value.fromText(Format.toString("text-%", index))

            case 1:
                key = Serialization.Value.fromU64(index)

            case 2:
                key = Serialization.Value.fromBytes([cast(u8, index & 0xFF), cast(u8, index >> 8)])

            case 3:
                var arrayKey = Serialization.Value.array()
                try arrayKey.append(Serialization.Value.fromS64(cast(s64, index)))
                key = arrayKey
            }
        }
        else
        {
            key = expect Serialization.Value.fromText(Format.toString("text-%", index))
        }

        try map.addEntry(key, Serialization.Value.fromU64(index))
    }

    var root = try Serialization.Value.record(typeId, 1)
    try root.addField(1, map)
    return root
}

func buildLongPrefixRoot()->Serialization.Value fail
{
    let typeId = expect Guid128.parse(TypeIdText)
    var map    = Serialization.Value.map()
    for reverseIndex in EntryCount
    {
        let index = EntryCount - reverseIndex - 1
        var keyBytes: Array!{u8}
        for _ in 30
        {
            keyBytes.add(0xAA)
        }

        keyBytes.add(cast(u8, index >> 8))
        keyBytes.add(cast(u8, index & 0xFF))
        try map.addEntry(Serialization.Value.fromBytes(keyBytes.toSlice()),
                         Serialization.Value.fromU64(index))
    }

    var root = try Serialization.Value.record(typeId, 1)
    try root.addField(1, map)
    return root
}

func runOne(label: string, root: *Serialization.Value, mode: string) fail
{
    let bytes = try Serialization.TagBin.encode(root)
    var samples: Array!{u64}
    if mode == "decode"
    {
        for _ in Rounds
        {
            var stopwatch: Time.Stopwatch
            stopwatch.start()
            for _ in Iterations
            {
                let sample = try Serialization.TagBin.decode(bytes.toSlice())
                Swag.require(sample.count() == 1)
            }

            stopwatch.stop()
            samples.add(stopwatch.elapsedMicroseconds() / Iterations)
        }

        Console.printf("% entries=% bytes=% decode=% us/op\n",
                       label,
                       EntryCount,
                       bytes.count,
                       median(ref samples))
        return
    }

    for _ in Rounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for _ in Iterations
        {
            let sample = try Serialization.TagBin.encode(root)
            Swag.require(sample.count == bytes.count)
        }

        stopwatch.stop()
        samples.add(stopwatch.elapsedMicroseconds() / Iterations)
    }

    Console.printf("% entries=% bytes=% encode=% us/op\n",
                   label,
                   EntryCount,
                   bytes.count,
                   median(ref samples))
}

#main
{
    let mode       = Env.argument(1) orelse "encode"
    var text       = try buildRoot(false)
    var mixed      = try buildRoot(true)
    var longPrefix = try buildLongPrefixRoot()
    try runOne("text-map", ref text, mode)
    try runOne("mixed-map", ref mixed, mode)
    try runOne("long-prefix-byte-map", ref longPrefix, mode)
}
