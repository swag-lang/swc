using Core

const ItemCount  = 10_000_u64
const Rounds     = 7
const Iterations = 20
const TypeIdText = "b84e8b99-7f6d-4c91-989c-d4e95e580001"

func buildRoot(useF64: bool)->Serialization.Value fail
{
    let typeId = expect Guid128.parse(TypeIdText)
    var values = Serialization.Value.array()
    for index in ItemCount
    {
        if useF64
        {
            try values.append(Serialization.Value.fromF64(cast(f64, index)))
        }
        else
        {
            try values.append(Serialization.Value.fromF32(cast(f32, index)))
        }
    }

    var root = try Serialization.Value.record(typeId, 1)
    try root.addField(1, values)
    return root
}

func buildBoolRoot()->Serialization.Value fail
{
    let typeId = expect Guid128.parse(TypeIdText)
    var values = Serialization.Value.array()
    for index in ItemCount
    {
        try values.append(Serialization.Value.fromBool(index % 3 == 0))
    }

    var root = try Serialization.Value.record(typeId, 1)
    try root.addField(1, values)
    return root
}

func median(samples: *Array!{u64})->u64
{
    samples.sort()
    return samples[samples.count / 2]
}

func runOne(label: string, root: *Serialization.Value) fail
{
    let expected  = try Serialization.TagBin.encode(root)
    let decoded   = try Serialization.TagBin.decode(expected.toSlice())
    let roundTrip = try Serialization.TagBin.encode(decoded)
    Swag.require(Slice.equals(expected.toSlice(), roundTrip.toSlice()),
                 "packed float arrays must keep their canonical bytes after decode")

    var samples: Array!{u64}
    for _ in Rounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for _ in Iterations
        {
            let bytes = try Serialization.TagBin.encode(root)
            Swag.require(bytes.count == expected.count)
        }

        stopwatch.stop()
        samples.add(stopwatch.elapsedMicroseconds() / Iterations)
    }

    Console.printf("% count=% bytes=% encode median=% us/op\n",
                   label,
                   ItemCount,
                   expected.count,
                   median(ref samples))
}

#main
{
    var values32 = try buildRoot(false)
    var values64 = try buildRoot(true)
    var booleans = try buildBoolRoot()
    try runOne("packed-f32", ref values32)
    try runOne("packed-f64", ref values64)
    try runOne("packed-bool", ref booleans)
}
