using Core

const BenchmarkRounds     = 7
const BenchmarkIterations = 80

#[Serialization.Schema("swag.benchmark.tagbin.static-corpus")]
#[Serialization.TagBinTypeId("e75d4d11-2a54-4b6f-8e10-f1a8b7ce0d31")]
#[Serialization.Version(1)]
struct BenchCorpus
{
    #[Serialization.TagBinFieldId(1)]
    rows: Array!{BenchRow}
}

#[Serialization.Version(1)]
#[Serialization.TagBinTypeId("095eef32-48a1-4d7e-9dc1-ae8f644fc209")]
struct BenchRow
{
    #[Serialization.TagBinFieldId(1)]
    id:      s64

    #[Serialization.TagBinFieldId(2)]
    name:    String

    #[Serialization.TagBinFieldId(3)]
    active:  bool

    #[Serialization.TagBinFieldId(4)]
    scores:  Array!{s32}

    #[Serialization.TagBinFieldId(5)]
    payload: Array!{u8}
}

func encodeTagBin(value: *const BenchCorpus)->Array!{u8} fail
{
    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    try encoder.writeAll(ref buffer, deref value)
    buffer.makeLinear()

    var result: Array!{u8}
    result.add(unwrap buffer.toSlice())
    return result
}

func encodeJson(value: *const BenchCorpus)->Array!{u8} fail
{
    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    try encoder.writeAll(ref buffer, deref value)
    buffer.makeLinear()

    var result: Array!{u8}
    result.add(unwrap buffer.toSlice())
    return result
}

func encodeTagBin2Typed(value: *const BenchCorpus)->Array!{u8} fail
{
    return try Serialization.TagBin2.encodeTyped(value, #typeof(BenchCorpus))
}

func encodeTagBin2Direct(value: *const BenchCorpus)->Array!{u8} fail
{
    var buffer: ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin2}
    try encoder.writeAll(ref buffer, deref value)
    buffer.makeLinear()

    var result: Array!{u8}
    result.add(unwrap buffer.toSlice())
    return result
}

func decodeTagBin2Direct(bytes: [..] const u8)->*BenchCorpus fail
{
    var decoder: Serialization.Decoder!{Serialization.Read.TagBin2}
    return try decoder.readAll!{BenchCorpus}(bytes)
}

const BenchRootRowsField  = 1_u32
const BenchRowIdField     = 1_u32
const BenchRowNameField   = 2_u32
const BenchRowActiveField = 3_u32
const BenchRowScoresField = 4_u32
const BenchRowPayloadField = 5_u32

func buildTagBin2Value(source: *const BenchCorpus, rootTypeId, rowTypeId: Guid128)->Serialization.Value fail
{
    var rows = Serialization.Value.array()
    for ref sourceRow in source.rows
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

func sameTagBin2Corpus(source: *const BenchCorpus, value: *const Serialization.Value, rootTypeId, rowTypeId: Guid128)->bool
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

func validRichTagBin2Corpus(value: *const Serialization.Value, rootTypeId, rowTypeId: Guid128)->bool
{
    if value.valueKind() != .Record or
       expect value.getTypeId() != rootTypeId or
       expect value.getSchemaVersion() != 1 or
       value.count() != 3 or
       not value.hasField(1) or not value.hasField(2) or not value.hasField(3)
    {
        return false
    }

    let formatValue  = unwrap value.findField(1)
    let versionValue = unwrap value.findField(2)
    let rows          = unwrap value.findField(3)
    if formatValue.valueKind() != .Text or
       expect formatValue.asText() != "swag.serialization.benchmark.corpus" or
       expect versionValue.asU64() != 1 or
       rows.valueKind() != .Array or rows.count() != 500
    {
        return false
    }

    for rowIndex in rows.count()
    {
        let row = expect rows.item(rowIndex)
        if row.valueKind() != .Record or
           expect row.getTypeId() != rowTypeId or
           expect row.getSchemaVersion() != 1 or
           row.count() != 7 or
           not row.hasField(1) or not row.hasField(2) or not row.hasField(3) or
           not row.hasField(4) or not row.hasField(5) or not row.hasField(6) or not row.hasField(7)
        {
            return false
        }

        let idValue      = unwrap row.findField(1)
        let nameValue    = unwrap row.findField(2)
        let activeValue  = unwrap row.findField(3)
        let scoresValue  = unwrap row.findField(4)
        let attrsValue   = unwrap row.findField(5)
        let payloadValue = unwrap row.findField(6)
        let unknownValue = unwrap row.findField(7)
        if idValue.valueKind() != .Signed or
           expect idValue.asS64() != cast(s64, rowIndex) or
           nameValue.valueKind() != .Text or
           activeValue.valueKind() != .Boolean or
           scoresValue.valueKind() != .Array or scoresValue.count() != 24 or
           attrsValue.valueKind() != .Map or attrsValue.count() != 8 or
           payloadValue.valueKind() != .Bytes or expect payloadValue.asBytes().count != 48 or
           unknownValue.valueKind() != .Map or unknownValue.count() != 2
        {
            return false
        }
    }
    return true
}

func sameCorpus(left: *const BenchCorpus, right: *const BenchCorpus)->bool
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
    let richPath  = Env.argument(2) orelse "tools/serialization-benchmark/corpus.tagbin2.bin"
    let json      = try File.readAllText(inputPath)
    let richBytes = try File.readAllBytes(richPath)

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
    let tagBin2Encoded = try Serialization.TagBin2.encode(ref tagBin2Root)
    let tagBin2Decoded = try Serialization.TagBin2.decode(tagBin2Encoded.toSlice())
    Swag.require(sameTagBin2Corpus(source, ref tagBin2Decoded, rootTypeId, rowTypeId),
                 "TagBin2 generic value round trip must preserve every static corpus field")

    let richRootTypeId = expect Guid128.parse("fbe02e30-c64b-4b17-8f37-53ceac992001")
    let richRowTypeId  = expect Guid128.parse("fbe02e30-c64b-4b17-8f37-53ceac992002")
    let richValue = try Serialization.TagBin2.decode(richBytes.toSlice())
    Swag.require(validRichTagBin2Corpus(ref richValue, richRootTypeId, richRowTypeId),
                 "TagBin2 reference rich corpus must have the expected root, rows, schema IDs, and field shapes")
    let richCanonical = try Serialization.TagBin2.encode(ref richValue)
    Swag.require(Slice.equals(richBytes.toSlice(), richCanonical.toSlice()),
                 "TagBin2 rich corpus must re-encode to its canonical reference bytes")

    let tagBin2TypedEncoded = try encodeTagBin2Typed(source)
    var tagBin2TypedDecoded: BenchCorpus
    try Serialization.TagBin2.decodeTyped(tagBin2TypedEncoded.toSlice(), ref tagBin2TypedDecoded, #typeof(BenchCorpus))
    Swag.require(sameCorpus(source, ref tagBin2TypedDecoded),
                 "TagBin2 typed round trip must preserve every static corpus field")
    Swag.require(Slice.equals(tagBin2Encoded.toSlice(), tagBin2TypedEncoded.toSlice()),
                 "TagBin2 generic Value and typed APIs must emit identical canonical bytes")

    let tagBin2DirectEncoded = try encodeTagBin2Direct(source)
    let tagBin2DirectDecoded = try decodeTagBin2Direct(tagBin2DirectEncoded.toSlice())
    defer Memory.delete(tagBin2DirectDecoded)
    Swag.require(sameCorpus(source, tagBin2DirectDecoded),
                 "TagBin2 direct encoder and decoder must preserve every static corpus field")
    Swag.require(Slice.equals(tagBin2Encoded.toSlice(), tagBin2DirectEncoded.toSlice()),
                 "TagBin2 generic Value and direct Encoder APIs must emit identical canonical bytes")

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
            let sample = try Serialization.TagBin2.encode(ref tagBin2Root)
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

    var tagBin2RichEncodeSamples: Array!{u64}
    for BenchmarkRounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for BenchmarkIterations
        {
            let sample = try Serialization.TagBin2.encode(ref richValue)
        }
        stopwatch.stop()
        tagBin2RichEncodeSamples.add(stopwatch.elapsedMicroseconds() / BenchmarkIterations)
    }

    var tagBin2RichDecodeSamples: Array!{u64}
    for BenchmarkRounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for BenchmarkIterations
        {
            let sample = try Serialization.TagBin2.decode(richBytes.toSlice())
        }
        stopwatch.stop()
        tagBin2RichDecodeSamples.add(stopwatch.elapsedMicroseconds() / BenchmarkIterations)
    }

    var tagBin2TypedEncodeSamples: Array!{u64}
    for BenchmarkRounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for BenchmarkIterations
        {
            let sample = try encodeTagBin2Typed(source)
        }
        stopwatch.stop()
        tagBin2TypedEncodeSamples.add(stopwatch.elapsedMicroseconds() / BenchmarkIterations)
    }

    var tagBin2TypedDecodeSamples: Array!{u64}
    for BenchmarkRounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for BenchmarkIterations
        {
            var sample: BenchCorpus
            try Serialization.TagBin2.decodeTyped(tagBin2TypedEncoded.toSlice(), ref sample, #typeof(BenchCorpus))
        }
        stopwatch.stop()
        tagBin2TypedDecodeSamples.add(stopwatch.elapsedMicroseconds() / BenchmarkIterations)
    }

    var tagBin2DirectEncodeSamples: Array!{u64}
    for BenchmarkRounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for BenchmarkIterations
        {
            let sample = try encodeTagBin2Direct(source)
        }
        stopwatch.stop()
        tagBin2DirectEncodeSamples.add(stopwatch.elapsedMicroseconds() / BenchmarkIterations)
    }

    var tagBin2DirectDecodeSamples: Array!{u64}
    for BenchmarkRounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for BenchmarkIterations
        {
            let sample = try decodeTagBin2Direct(tagBin2DirectEncoded.toSlice())
            Memory.delete(sample)
        }
        stopwatch.stop()
        tagBin2DirectDecodeSamples.add(stopwatch.elapsedMicroseconds() / BenchmarkIterations)
    }

    var tagBin2GraphBuildSamples: Array!{u64}
    for BenchmarkRounds
    {
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        for BenchmarkIterations
        {
            let sample = try buildTagBin2Value(source, rootTypeId, rowTypeId)
        }
        stopwatch.stop()
        tagBin2GraphBuildSamples.add(stopwatch.elapsedMicroseconds() / BenchmarkIterations)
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
                   median(ref encodeSamples),
                   median(ref decodeSamples))
    Console.printf("Swag TagBin2 generic static subset: rows=% bytes=% encode median=% us/op decode median=% us/op\n",
                   source.rows.count,
                   tagBin2Encoded.count,
                   median(ref tagBin2EncodeSamples),
                   median(ref tagBin2DecodeSamples))
    Console.printf("Swag TagBin2 generic rich subset: rows=% bytes=% encode median=% us/op decode median=% us/op\n",
                   500,
                   richBytes.count,
                   median(ref tagBin2RichEncodeSamples),
                   median(ref tagBin2RichDecodeSamples))
    Console.printf("Swag TagBin2 typed static subset: rows=% bytes=% encode end-to-end median=% us/op decode end-to-end median=% us/op graph-build median=% us/op\n",
                   source.rows.count,
                   tagBin2TypedEncoded.count,
                   median(ref tagBin2TypedEncodeSamples),
                   median(ref tagBin2TypedDecodeSamples),
                   median(ref tagBin2GraphBuildSamples))
    Console.printf("Swag TagBin2 direct Encoder/Decoder static subset: rows=% bytes=% encode median=% us/op decode median=% us/op\n",
                   source.rows.count,
                   tagBin2DirectEncoded.count,
                   median(ref tagBin2DirectEncodeSamples),
                   median(ref tagBin2DirectDecodeSamples))
    Console.printf("Swag JSON static subset: rows=% bytes=% encode median=% us/op decode median=% us/op\n",
                   source.rows.count,
                   jsonEncoded.count,
                   median(ref jsonEncodeSamples),
                   median(ref jsonDecodeSamples))
}

#main
{
    try runBenchmark()
}
