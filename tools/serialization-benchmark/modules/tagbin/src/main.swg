using Core

const BenchmarkRounds     = 7
const BenchmarkIterations = 80

#[Serialization.Schema("swag.benchmark.tagbin.static-corpus")]
struct BenchCorpus
{
    rows: Array!{BenchRow}
}

#[Serialization.Version(1)]
struct BenchRow
{
    id:      s64
    name:    String
    active:  bool
    scores:  Array!{s32}
    payload: Array!{u8}
}

func encodeTagBin(value: const *BenchCorpus)->Array!{u8} fail
{
    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    try encoder.writeAll(&buffer, value[])
    buffer.makeLinear()

    var result: Array!{u8}
    result.add(unwrap buffer.toSlice())
    return result
}

func encodeJson(value: const *BenchCorpus)->Array!{u8} fail
{
    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    try encoder.writeAll(&buffer, value[])
    buffer.makeLinear()

    var result: Array!{u8}
    result.add(unwrap buffer.toSlice())
    return result
}

const BenchRootRowsField  = 1_u32
const BenchRowIdField     = 1_u32
const BenchRowNameField   = 2_u32
const BenchRowActiveField = 3_u32
const BenchRowScoresField = 4_u32
const BenchRowPayloadField = 5_u32

func buildTagBin2Value(source: const *BenchCorpus, rootTypeId, rowTypeId: Guid128)->Serialization.Value fail
{
    var rows = Serialization.Value.array()
    for &sourceRow in source.rows
    {
        var row = try Serialization.Value.record(rowTypeId, 1)
        try row.addField(BenchRowIdField, Serialization.Value.fromS64(sourceRow.id))
        try row.addField(BenchRowNameField, try Serialization.Value.fromText(cast(string, sourceRow.name.toSlice())))
        try row.addField(BenchRowActiveField, Serialization.Value.fromBool(sourceRow.active))

        var scores = Serialization.Value.array()
        for score in sourceRow.scores
        {
            try scores.append(Serialization.Value.fromS64(cast(s64, score)))
        }
        try row.addField(BenchRowScoresField, scores)
        try row.addField(BenchRowPayloadField, Serialization.Value.fromBytes(sourceRow.payload.toSlice()))
        try rows.append(row)
    }

    var root = try Serialization.Value.record(rootTypeId, 1)
    try root.addField(BenchRootRowsField, rows)
    return root
}

func sameTagBin2Corpus(source: const *BenchCorpus, value: const *Serialization.Value, rootTypeId, rowTypeId: Guid128)->bool
{
    if value.valueKind() != .Record or
       expect value.getTypeId() != rootTypeId or
       expect value.getSchemaVersion() != 1 or
       value.count() != 1 or
       not value.hasField(BenchRootRowsField)
    {
        return false
    }

    let rows = unwrap value.findField(BenchRootRowsField)
    if rows.valueKind() != .Array or rows.count() != source.rows.count
    {
        return false
    }

    for index in source.rows.count
    {
        let sourceRow = source.rows[index]
        let row       = expect rows.item(index)
        if row.valueKind() != .Record or
           expect row.getTypeId() != rowTypeId or
           expect row.getSchemaVersion() != 1 or
           row.count() != 5 or
           not row.hasField(BenchRowIdField) or
           not row.hasField(BenchRowNameField) or
           not row.hasField(BenchRowActiveField) or
           not row.hasField(BenchRowScoresField) or
           not row.hasField(BenchRowPayloadField)
        {
            return false
        }

        let idValue      = unwrap row.findField(BenchRowIdField)
        let nameValue    = unwrap row.findField(BenchRowNameField)
        let activeValue  = unwrap row.findField(BenchRowActiveField)
        let scoresValue  = unwrap row.findField(BenchRowScoresField)
        let payloadValue = unwrap row.findField(BenchRowPayloadField)
        if scoresValue.valueKind() != .Array or
           scoresValue.count() != sourceRow.scores.count or
           payloadValue.valueKind() != .Bytes or
           expect idValue.asS64() != sourceRow.id or
           expect nameValue.asText() != sourceRow.name or
           expect activeValue.asBool() != sourceRow.active
        {
            return false
        }

        for scoreIndex in sourceRow.scores.count
        {
            if expect (try scoresValue.item(scoreIndex)).asS64() != cast(s64, sourceRow.scores[scoreIndex])
            {
                return false
            }
        }

        if not Slice.equals(expect payloadValue.asBytes().toSlice(), sourceRow.payload.toSlice())
        {
            return false
        }
    }
    return true
}

func sameCorpus(left: const *BenchCorpus, right: const *BenchCorpus)->bool
{
    if left.rows.count != right.rows.count
    {
        return false
    }

    for leftRow, index in left.rows
    {
        let rightRow = right.rows[index]
        if leftRow.id != rightRow.id or
           leftRow.name != rightRow.name or
           leftRow.active != rightRow.active or
           not Slice.equals(leftRow.scores.toSlice(), rightRow.scores.toSlice()) or
           not Slice.equals(leftRow.payload.toSlice(), rightRow.payload.toSlice())
        {
            return false
        }
    }
    return true
}

func median(samples: *Array!{u64})->u64
{
    samples.sort()
    return samples[samples.count / 2]
}

func runBenchmark() fail
{
    let inputPath = Env.argument(1) orelse "tools/serialization-benchmark/static.corpus.json"
    let json      = try File.readAllText(inputPath)

    var jsonDecoder: Serialization.Decoder!{Serialization.Read.Json}
    let source = try jsonDecoder.readAll!{BenchCorpus}(json.toSlice())
    defer Memory.delete(source)

    let encoded = try encodeTagBin(source)
    var tagBinDecoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = try tagBinDecoder.readAll!{BenchCorpus}(encoded.toSlice())
    defer Memory.delete(decoded)

    Swag.require(sameCorpus(source, decoded), "TagBin round trip must preserve every static corpus field")

    let rootTypeId = expect Guid128.parse("e75d4d11-2a54-4b6f-8e10-f1a8b7ce0d31")
    let rowTypeId  = expect Guid128.parse("095eef32-48a1-4d7e-9dc1-ae8f644fc209")
    let tagBin2Root = try buildTagBin2Value(source, rootTypeId, rowTypeId)
    let tagBin2Encoded = try Serialization.TagBin2.encode(&tagBin2Root)
    let tagBin2Decoded = try Serialization.TagBin2.decode(tagBin2Encoded.toSlice())
    Swag.require(sameTagBin2Corpus(source, &tagBin2Decoded, rootTypeId, rowTypeId),
                 "TagBin2 generic value round trip must preserve every static corpus field")

    let jsonEncoded = try encodeJson(source)
    var jsonOutputDecoder: Serialization.Decoder!{Serialization.Read.Json}
    let jsonDecoded = try jsonOutputDecoder.readAll!{BenchCorpus}(jsonEncoded.toSlice())
    defer Memory.delete(jsonDecoded)
    Swag.require(sameCorpus(source, jsonDecoded), "JSON round trip must preserve every static corpus field")

    var encodeSamples: Array!{u64}
    for BenchmarkRounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for BenchmarkIterations
        {
            let sample = try encodeTagBin(source)
        }
        stopwatch.stop()
        encodeSamples.add(stopwatch.elapsedMicroseconds() / BenchmarkIterations)
    }

    var decodeSamples: Array!{u64}
    for BenchmarkRounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for BenchmarkIterations
        {
            var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
            let sample = try decoder.readAll!{BenchCorpus}(encoded.toSlice())
            Memory.delete(sample)
        }
        stopwatch.stop()
        decodeSamples.add(stopwatch.elapsedMicroseconds() / BenchmarkIterations)
    }

    var tagBin2EncodeSamples: Array!{u64}
    for BenchmarkRounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for BenchmarkIterations
        {
            let sample = try Serialization.TagBin2.encode(&tagBin2Root)
        }
        stopwatch.stop()
        tagBin2EncodeSamples.add(stopwatch.elapsedMicroseconds() / BenchmarkIterations)
    }

    var tagBin2DecodeSamples: Array!{u64}
    for BenchmarkRounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for BenchmarkIterations
        {
            let sample = try Serialization.TagBin2.decode(tagBin2Encoded.toSlice())
        }
        stopwatch.stop()
        tagBin2DecodeSamples.add(stopwatch.elapsedMicroseconds() / BenchmarkIterations)
    }

    var jsonEncodeSamples: Array!{u64}
    for BenchmarkRounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for BenchmarkIterations
        {
            let sample = try encodeJson(source)
        }
        stopwatch.stop()
        jsonEncodeSamples.add(stopwatch.elapsedMicroseconds() / BenchmarkIterations)
    }

    var jsonDecodeSamples: Array!{u64}
    for BenchmarkRounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for BenchmarkIterations
        {
            var decoder: Serialization.Decoder!{Serialization.Read.Json}
            let sample = try decoder.readAll!{BenchCorpus}(jsonEncoded.toSlice())
            Memory.delete(sample)
        }
        stopwatch.stop()
        jsonDecodeSamples.add(stopwatch.elapsedMicroseconds() / BenchmarkIterations)
    }

    Console.printf("Swag TagBin v1 static subset: rows=% bytes=% encode median=% us/op decode median=% us/op\n",
                   source.rows.count,
                   encoded.count,
                   median(&encodeSamples),
                   median(&decodeSamples))
    Console.printf("Swag TagBin2 generic static subset: rows=% bytes=% encode median=% us/op decode median=% us/op\n",
                   source.rows.count,
                   tagBin2Encoded.count,
                   median(&tagBin2EncodeSamples),
                   median(&tagBin2DecodeSamples))
    Console.printf("Swag JSON static subset: rows=% bytes=% encode median=% us/op decode median=% us/op\n",
                   source.rows.count,
                   jsonEncoded.count,
                   median(&jsonEncodeSamples),
                   median(&jsonDecodeSamples))
}

#main
{
    try runBenchmark()
}
