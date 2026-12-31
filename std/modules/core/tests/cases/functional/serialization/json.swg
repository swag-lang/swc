#global private

using Swag

#test
{
    struct Adapter
    {
        name: string
        identity: string
    }

    var payload = Adapter{"gpu \"A\"", ""}
    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    var buffer:  ConcatBuffer
    expect encoder.writeAll(ref buffer, payload)
    Swag.require(buffer.toString() == "{\"name\":\"gpu \\\"A\\\"\",\"identity\":\"\"}")
}

struct JsonPair
{
    x: s32
    y: s32
}

struct JsonPayload
{
    id:     u32
    active: bool
    name:   String
    counts: Array!{s32}
    pair:   JsonPair
    fixed:  [3] u8

    #[Serialization.NoSerialize]
    transient: s32
}

struct JsonStringPayload
{
    text: String
}

struct JsonFloatPayload
{
    value: f64
}

struct JsonF32Payload
{
    value: f32
}

struct JsonInvariantFloatPayload
{
    value32: f32
    value64: f64
}

enum JsonStringState: string
{
    Idle = "idle"
    Busy = "busy"
}

enum JsonArrayState: [3] const u32
{
    Idle = [1, 2, 3]
    Busy = [4, 5, 6]
}

struct JsonStringEnumPayload
{
    state: JsonStringState = .Idle
}

struct JsonArrayEnumPayload
{
    state: JsonArrayState
}

struct JsonKeyPayload
{
    #[Serialization.Key("wireName")]
    sourceName: u32
}

struct JsonDefaultItem
{
    count: u32  = 27
    valid: bool = true
}

struct JsonOldTextAllocator
{
    #[Swag.Align(16)]
    storage:  [128] u8
    released: bool
}

impl Swag.IAllocator for JsonOldTextAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        Swag.require(request.size <= .storage.count)
        request.address = ref .storage[0]
    }

    mtd impl realloc(request: *Swag.AllocatorRequest) => .alloc(request)

    mtd impl free(request: *Swag.AllocatorRequest)
    {
        Swag.require(request.address == ref .storage[0] and not .released)
        .released = true
    }
}

func makeJsonPayload()->JsonPayload
{
    var result: #returntype

    let seed: [3] s32 = [-1, 0, 4]
    result.id     = 7
    result.active = true
    result.name   = "core"
    result.counts.add(seed)
    result.pair      = {x: 3, y: -2}
    result.fixed     = [1, 2, 3]
    result.transient = 99
    return result
}

func assertJsonPayload(value: JsonPayload)->bool
{
    return value.id == 7 and
           value.active and
           value.name == "core" and
           Slice.equals(value.counts.toSlice(), [-1, 0, 4]) and
           value.pair.x == 3 and
           value.pair.y == -2 and
           value.fixed[0] == 1 and
           value.fixed[1] == 2 and
           value.fixed[2] == 3
}

#test
{
    const Input = #raw """{"text\u002fplain":"16512","nested":{"other":true}}"""
    var reader: Serialization.Read.Json
    expect reader.startRead(Input)
    Swag.require(not reader.objectHasOnlyProperties(["text/plain", "nested"]))

    discard expect reader.beginStruct(null, null)
    Swag.require(reader.objectHasOnlyProperties(["text/plain", "nested", "unused"]))
    Swag.require(not reader.objectHasOnlyProperties(["text/plain"]))
    Swag.require(not reader.objectHasOnlyProperties(["TEXT/PLAIN", "nested"]))
    let position = reader.stream.position()
    Swag.require((expect reader.objectPropertySource("text/plain")) == "\"16512\"")
    Swag.require((expect reader.objectPropertySource("nested")) == """{"other":true}""")
    Swag.require((expect reader.objectPropertySource("missing")) == null and reader.stream.position() == position)
    expect reader.endStruct()
    expect reader.endRoot()
}

#test
{
    let payload = makeJsonPayload()

    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    encoder.serializer.options.saveBlanks = false

    var buffer: ConcatBuffer
    expect encoder.writeAll(ref buffer, payload)
    let json = buffer.toString()
    Swag.require(json == "{\"id\":7,\"active\":true,\"name\":\"core\",\"counts\":[-1,0,4],\"pair\":{\"x\":3,\"y\":-2},\"fixed\":[1,2,3]}")
    Swag.require(json.indexOf("transient") == Swag.U64.Max)

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let decoded = expect decoder.readAll!{JsonPayload}(json.toSlice())
    #assert(#typeof(decoded) == *JsonPayload)
    defer Memory.delete(decoded)
    Swag.require(assertJsonPayload(deref decoded))
    Swag.require(decoded.transient == 0)
}

#test
{
    let validInput:   string = "{\"state\":[4,5,6]}"
    var validDecoder: Serialization.Decoder!{Serialization.Read.Json}
    let decoded = expect validDecoder.readAll!{JsonArrayEnumPayload}(cast([..] const u8, validInput))
    defer Memory.delete(decoded)
    Swag.require(decoded.state == .Busy)

    let invalidInput:   string = "{\"state\":[4,5,7]}"
    var invalidDecoder: Serialization.Decoder!{Serialization.Read.Json}
    requireError(try CoreTests.readAndDelete!{JsonArrayEnumPayload, Serialization.Read.Json}(ref invalidDecoder, cast([..] const u8, invalidInput)))
}

#test
{
    let validInput:   string = "{\"state\":\"busy\"}"
    var validDecoder: Serialization.Decoder!{Serialization.Read.Json}
    let decoded = expect validDecoder.readAll!{JsonStringEnumPayload}(cast([..] const u8, validInput))
    defer Memory.delete(decoded)
    Swag.require(decoded.state == .Busy)

    let input = "{\"state\":\"missing\"}"
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    requireError(try CoreTests.readAndDelete!{JsonStringEnumPayload, Serialization.Read.Json}(ref decoder, cast([..] const u8, input)))
}

// Permissive reading leaves a required string enum valid and continues with the next field.
#test
{
    struct Record
    {
        state: JsonStringState = .Busy
        tail:  u32
    }

    var payload: Record
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    decoder.flags = .IgnoreStructFieldError
    expect decoder.start("{\"state\":\"unknown\",\"tail\":73}")
    expect decoder.readTypedContent(ref payload, Record)
    expect decoder.end()
    Swag.require(payload.state == .Busy and payload.tail == 73)
}

#test
{
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    for source in ["{\"\":0,\"\\u0000\":9,\"wire\\u004eame\":42}", "{\"wireName\":42,\"café\":0}"]
    {
        let decoded = expect decoder.readAll!{JsonKeyPayload}(source)
        defer Memory.delete(decoded)
        Swag.require(decoded.sourceName == 42)
    }
}

#test
{
    let payload = makeJsonPayload()

    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    encoder.serializer.options.saveBlanks  = true
    encoder.serializer.options.indentLevel = 2

    var buffer: ConcatBuffer
    expect encoder.writeAll(ref buffer, payload)
    let json = buffer.toString()
    Swag.require(json == "{\n  \"id\": 7,\n  \"active\": true,\n  \"name\": \"core\",\n  \"counts\": [\n    -1,\n    0,\n    4\n  ],\n  \"pair\": {\n    \"x\": 3,\n    \"y\": -2\n  },\n  \"fixed\": [\n    1,\n    2,\n    3\n  ]\n}")
}

#test
{
    let json: String = "{\n  \"id\": 8,\n  \"active\": false,\n  \"name\": null,\n  \"counts\": [9, 8],\n  \"pair\": {\"x\": -1, \"y\": 2},\n  \"fixed\": [5, 6, 7]\n}"

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let decoded = expect decoder.readAll!{JsonPayload}(json.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.id == 8)
    Swag.require(not decoded.active)
    Swag.require(decoded.name.isNullOrEmpty())
    Swag.require(Slice.equals(decoded.counts.toSlice(), [9, 8]))
    Swag.require(decoded.pair.x == -1)
    Swag.require(decoded.pair.y == 2)
    Swag.require(decoded.fixed[0] == 5)
    Swag.require(decoded.fixed[1] == 6)
    Swag.require(decoded.fixed[2] == 7)
    Swag.require(decoded.transient == 0)
}

#test
{
    let interoperable: String = "{\"unknown\":{\"nested\":[true,null,{\"x\":1}]},\"fixed\":[1,2,3],\"name\":\"core\",\"pair\":{\"y\":-2,\"ignored\":9,\"x\":3},\"id\":7,\"active\":true,\"counts\":[-1,0,4]}"

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let decoded = expect decoder.readAll!{JsonPayload}(interoperable.toSlice())
    defer Memory.delete(decoded)
    Swag.require(assertJsonPayload(deref decoded))

    let missing: String = "{\"id\":12}"
    let partial         = expect decoder.readAll!{JsonPayload}(missing.toSlice())
    defer Memory.delete(partial)
    Swag.require(partial.id == 12)
    Swag.require(not partial.active)
    Swag.require(partial.name.isNullOrEmpty())
    Swag.require(partial.counts.isEmpty())
}

#test
{
    var payload = JsonFloatPayload{value: cast #bit (f64, 0x7FF8000000000000_u64)}
    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    var buffer:  ConcatBuffer
    expect encoder.writeAll(ref buffer, payload)
    Swag.require(buffer.toString() == "{\"value\":null}")
}

#test
{
    let previous = Globalization.currentCulture()
    defer Globalization.setCurrentCulture(deref previous)
    var culture = deref previous
    culture.numberFormat = Globalization.CultureInfo.fromName("fr-FR").numberFormat
    Globalization.setCurrentCulture(culture)

    let payload = JsonInvariantFloatPayload{value32: 1.25, value64: 1.25}
    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    var buffer:  ConcatBuffer
    expect encoder.writeAll(ref buffer, payload)
    let json = buffer.toString()
    Swag.require(json == "{\"value32\":1.25,\"value64\":1.25}")

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let decoded = expect decoder.readAll!{JsonInvariantFloatPayload}(json.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.value32 == 1.25_f32)
    Swag.require(decoded.value64 == 1.25_f64)
    Swag.require(Globalization.currentCulture().numberFormat.decimalSeparator == ',')
}

func expectJsonInteger!{T}(input: string, expected: T, encoded: string = "")
{
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    var value:   T
    expect decoder.start(input)
    expect decoder.readTypedContent(ref value, T)
    expect decoder.end()
    Swag.require(value == expected, input)

    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    var buffer:  ConcatBuffer
    expect encoder.start(ref buffer, T)
    expect encoder.writeValue(ref value, T)
    expect encoder.end()
    Swag.require(buffer.toString() == (encoded.count ? encoded : input), input)
}

func rejectJsonIntegers!{T}(initial: T, inputs: [..] const string)
{
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    for input in inputs
    {
        var value = initial
        expect decoder.start(input)
        var outcome: Swag.Error
        catch decoder.readTypedContent(ref value, T) into outcome
        Swag.require(outcome.value() is Errors.SyntaxError, input)
        Swag.require(value == initial, input)
    }
}

// Every integer width reads and writes its exact decimal endpoints, including values above 2^53.
#test
{
    expectJsonInteger("-128", Swag.S8.Min)
    expectJsonInteger("127", Swag.S8.Max)
    expectJsonInteger("-32768", Swag.S16.Min)
    expectJsonInteger("32767", Swag.S16.Max)
    expectJsonInteger("-2147483648", Swag.S32.Min)
    expectJsonInteger("2147483647", Swag.S32.Max)
    expectJsonInteger("-9223372036854775808", Swag.S64.Min)
    expectJsonInteger("9223372036854775807", Swag.S64.Max)
    expectJsonInteger("0", 0_u8)
    expectJsonInteger("255", Swag.U8.Max)
    expectJsonInteger("0", 0_u16)
    expectJsonInteger("65535", Swag.U16.Max)
    expectJsonInteger("0", 0_u32)
    expectJsonInteger("4294967295", Swag.U32.Max)
    expectJsonInteger("0", 0_u64)
    expectJsonInteger("18446744073709551615", Swag.U64.Max)

    expectJsonInteger("-9007200000000001", -9_007_200_000_000_001_s64)
    expectJsonInteger("9007200000000001", 9_007_200_000_000_001_u64)

    expectJsonInteger("-0", 0_s8, "0")
    expectJsonInteger("-0", 0_s16, "0")
    expectJsonInteger("-0", 0_s32, "0")
    expectJsonInteger("-0", 0_s64, "0")
}

// Wide integer sequences preserve digit groups, separators, and the following field.
#test
{
    struct GroupedIntegers
    {
        signed:   Array!{s64}
        unsigned: [8] u64
        tail:     u32
    }

    const SignedTokens   = "1234567,\t-12345678,123456789\r,-123456789012345\n,1000000000000000, -12345678901234567,\r\n9223372036854775807,-9223372036854775808"
    const UnsignedTokens = "7654321 ,87654321,987654321,987654321012345\t,9876543200000001,98765432100000000,9876543210987654321,18446744073709551615"
    const Signed         = [1_234_567_s64, -12_345_678, 123_456_789, -123_456_789_012_345,
                            1_000_000_000_000_000, -12_345_678_901_234_567, Swag.S64.Max, Swag.S64.Min]
    const Unsigned = [7_654_321_u64, 87_654_321, 987_654_321, 987_654_321_012_345,
                      9_876_543_200_000_001, 98_765_432_100_000_000, 9_876_543_210_987_654_321, Swag.U64.Max]
    let input   = Format.toString("{\"signed\":[%],\"unsigned\":[%],\"tail\":41}", SignedTokens, UnsignedTokens)
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let decoded = expect decoder.readAll!{GroupedIntegers}(input.toSlice())
    defer Memory.delete(decoded)
    Swag.require(Slice.equals(decoded.signed.toSlice(), Signed))
    Swag.require(Slice.equals(decoded.unsigned, Unsigned))
    Swag.require(decoded.tail == 41)

    // A bad token after a valid group must leave the existing array intact.
    const Invalid = ["012345678", "-012345678901234567", "123456.7", "1234567e1",
                     "12345678.0", "12345678:9", "1234567890123456e+1", "9223372036854775808"]
    for token in Invalid
    {
        let invalid = Format.toString("[12345678,%,7]", token)
        expect decoder.start(invalid)
        var outcome: Swag.Error
        catch decoder.readTypedContent(ref decoded.signed, Array!{s64}) into outcome
        Swag.require(outcome.value() is Errors.SyntaxError, token)
        Swag.require(Slice.equals(decoded.signed.toSlice(), Signed), token)
    }
}

// Typed integer reads reject out-of-range values and non-integer JSON number spellings.
#test
{
    rejectJsonIntegers(7_s8, ["-129", "128"])
    rejectJsonIntegers(7_s16, ["-32769", "32768"])
    rejectJsonIntegers(7_s32, ["-2147483649", "2147483648"])
    rejectJsonIntegers(7_s64, ["-9223372036854775809", "9223372036854775808", "-", "000", "-01", "1.0", "-1.25", "2e0", "1E+1"])
    rejectJsonIntegers(7_u8, ["256", "-0"])
    rejectJsonIntegers(7_u16, ["65536", "-0"])
    rejectJsonIntegers(7_u32, ["4294967296", "-0"])
    rejectJsonIntegers(7_u64, ["18446744073709551616", "-0", "-1", "01", "0.0", "1.25", "2e0", "1e-1"])
}

// JSON signed numbers always use an ASCII hyphen, even with a different locale sign.
#test
{
    let previous = Globalization.currentCulture()
    defer Globalization.setCurrentCulture(deref previous)
    var culture = deref previous
    culture.numberFormat.negativeSign = '~'
    culture.numberFormat.positiveSign = '^'
    Globalization.setCurrentCulture(culture)

    expectJsonInteger("-128", Swag.S8.Min)
    expectJsonInteger("-9223372036854775808", Swag.S64.Min)
    expectJsonInteger("-0", 0_s64, "0")
    rejectJsonIntegers(7_s64, ["~1", "^1", "+1"])
    let format = ref Globalization.currentCulture().numberFormat
    Swag.require(format.negativeSign == '~' and format.positiveSign == '^')
}

// These numeric fixtures have no whitespace inside strings.
func stripJsonFixtureBlanks(input: string)->String
{
    var normalized: ConcatBuffer
    for byte in cast([..] const u8, input)
    {
        if byte != ' ' and byte != '\n' and byte != '\r' and byte != '\t'
        {
            normalized.addNative(byte)
        }
    }

    return normalized.toString()
}

// Compact arrays span several output chunks and match the generic pretty encoder's values.
#test
{
    struct Series
    {
        signed:   Array!{s64}
        unsigned: [55] u64
        empty:    Array!{u16}
        tail:     u8
    }

    const Values = [Swag.S64.Min, 0_s64, 9_007_200_000_000_001_s64, -1_s64]
    const Tokens = "-9223372036854775808,0,9007200000000001,-1"
    var series:   Series
    var expected: ConcatBuffer
    expected.addBytes("{\"signed\":[")
    for index in 32
    {
        series.signed.add(Values)
        if index
        {
            expected.addBytes(",")
        }

        expected.addBytes(Tokens)
    }

    expected.addBytes("],\"unsigned\":[")
    for index in series.unsigned.count
    {
        series.unsigned[index] = Swag.U64.Max
        if index
        {
            expected.addBytes(",")
        }

        expected.addBytes("18446744073709551615")
    }

    series.tail = 7
    expected.addBytes("],\"empty\":[],\"tail\":7}")
    let expectedJson = expected.toString()

    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    var compact: ConcatBuffer
    compact.setBucketSize(31)
    expect encoder.writeAll(ref compact, series)
    let compactJson = compact.toString()
    Swag.require(compactJson == expectedJson)

    var pretty: ConcatBuffer
    encoder.serializer.options.saveBlanks = true
    expect encoder.writeAll(ref pretty, series)
    let prettyJson = pretty.toString()
    Swag.require(stripJsonFixtureBlanks(prettyJson) == expectedJson)

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    for json in [compactJson, prettyJson]
    {
        let decoded = expect decoder.readAll!{Series}(json.toSlice())
        defer Memory.delete(decoded)
        Swag.require(Slice.equals(decoded.signed.toSlice(), series.signed.toSlice()))
        Swag.require(Slice.equals(decoded.unsigned, series.unsigned))
        Swag.require(decoded.empty.isEmpty() and decoded.tail == 7)
    }
}

// Floating-point arrays keep their IEEE values through both JSON layouts.
#test
{
    struct Series
    {
        values: Array!{f64}
        fixed:  [4] f32
    }

    const Input = #raw """{"values":[-0,1.25e+02,-2.5E-1,5e-324],"fixed":[-0.0,1.25e-1,1.25E+06,1.401298464324817e-45]}"""
    const Expected = #raw """{"values":[-0,125,-0.25,5e-324],"fixed":[-0,0.125,1.25e+06,1.401298464324817e-45]}"""
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let decoded = expect decoder.readAll!{Series}(Input)
    defer Memory.delete(decoded)
    Swag.require(decoded.values.count == 4)
    Swag.require(cast #bit (u64, decoded.values[0]) == 0x8000000000000000_u64)
    Swag.require(decoded.values[1] == 125 and decoded.values[2] == -0.25)
    Swag.require(cast #bit (u64, decoded.values[3]) == 1)
    Swag.require(cast #bit (u32, decoded.fixed[0]) == 0x80000000_u32)
    Swag.require(decoded.fixed[1] == 0.125 and decoded.fixed[2] == 1_250_000)
    Swag.require(cast #bit (u32, decoded.fixed[3]) == 1)

    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    var compact: ConcatBuffer
    compact.setBucketSize(11)
    expect encoder.writeAll(ref compact, deref decoded)
    let compactJson = compact.toString()
    Swag.require(compactJson == Expected, compactJson)

    var pretty: ConcatBuffer
    encoder.serializer.options.saveBlanks = true
    expect encoder.writeAll(ref pretty, deref decoded)
    Swag.require(stripJsonFixtureBlanks(pretty.toString()) == compactJson)

    decoded.values[1] = cast #bit (f64, 0x7FF8000000000000_u64)
    decoded.fixed[2]  = cast #bit (f32, 0x7F800000_u32)
    var nonFinite: ConcatBuffer
    encoder.serializer.options.saveBlanks = false
    expect encoder.writeAll(ref nonFinite, deref decoded)
    Swag.require(nonFinite.toString() == #raw """{"values":[-0,null,-0.25,5e-324],"fixed":[-0,0.125,null,1.401298464324817e-45]}""")
}

// Pretty numeric arrays keep their exact layout across indentation and output bucket boundaries.
#test
{
    struct Series
    {
        ints:        Array!{s64}
        fixedInts:   [2] u16
        floats:      Array!{f64}
        fixedFloats: [2] f32
        emptyInts:   Array!{u64}
        emptyFloats: Array!{f32}
    }

    struct Line
    {
        depth: u32
        text:  string
    }

    const Lines = [
        Line{0, "{\n"},
        Line{1, "\"ints\": [\n"},
        Line{2, "-9223372036854775808,\n"},
        Line{2, "0\n"},
        Line{1, "],\n"},
        Line{1, "\"fixedInts\": [\n"},
        Line{2, "65535,\n"},
        Line{2, "3\n"},
        Line{1, "],\n"},
        Line{1, "\"floats\": [\n"},
        Line{2, "0.125,\n"},
        Line{2, "null\n"},
        Line{1, "],\n"},
        Line{1, "\"fixedFloats\": [\n"},
        Line{2, "null,\n"},
        Line{2, "-0\n"},
        Line{1, "],\n"},
        Line{1, "\"emptyInts\": [\n"},
        Line{1, "],\n"},
        Line{1, "\"emptyFloats\": [\n"},
        Line{1, "]\n"},
        Line{0, "}"}]

    var series: Series
    series.ints.add([Swag.S64.Min, 0_s64])
    series.fixedInts = [Swag.U16.Max, 3]
    series.floats.add([0.125_f64, cast #bit(f64, 0x7FF8000000000000_u64)])
    series.fixedFloats = [cast #bit(f32, 0xFF800000_u32), cast #bit(f32, 0x80000000_u32)]

    for width in [0_u32, 2, 64, 67]
    {
        var expected: String
        for line in Lines
        {
            for _ in line.depth * width
            {
                expected.append(' '_u8)
            }

            expected.append(line.text)
        }

        var actual: ConcatBuffer
        actual.setBucketSize(11)
        var encoder: Serialization.Encoder!{Serialization.Write.Json}
        encoder.serializer.options.saveBlanks  = true
        encoder.serializer.options.indentLevel = width
        expect encoder.writeAll(ref actual, series)
        Swag.require(actual.toString() == expected)
    }
}

#test
{
    const InvalidFloats = [
        "{\"value\":1e39}",
        "{\"value\":-1e39}"]
    for input in InvalidFloats
    {
        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        requireError(try CoreTests.readAndDelete!{JsonF32Payload, Serialization.Read.Json}(ref decoder, cast([..] const u8, input)))
    }

    const InvalidF64 = ["{\"value\":1e309}", "{\"value\":-1e309}"]
    for input in InvalidF64
    {
        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        requireError(try CoreTests.readAndDelete!{JsonFloatPayload, Serialization.Read.Json}(ref decoder, cast([..] const u8, input)))
    }
}

// Both scalar and typed sequence reads round the original decimal to f32.
#test
{
    struct Floats
    {
        value:  f32
        values: Array!{f32}
    }

    const Input = #raw """{"value":1.000000059604644775390626,"values":[1.000000178813934326171874,7.00649232162408536e-46]}"""
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let decoded = expect decoder.readAll!{Floats}(Input)
    defer Memory.delete(decoded)
    Swag.require(cast #bit (u32, decoded.value) == 0x3F800001)
    Swag.require(decoded.values.count == 2)
    Swag.require(cast #bit (u32, decoded.values[0]) == 0x3F800001)
    Swag.require(cast #bit (u32, decoded.values[1]) == 1)
}

// Short decimals and equivalent scientific forms keep the same bits at both precisions.
#test
{
    const Expected64 = [0x8000_0000_0000_0000_u64,
                        0xC028_C000_0000_0000, 0xC028_C000_0000_0000,
                        0x3FF3_C0CA_428C_59DD, 0x3FF3_C0CA_428C_59DD,
                        0x3FF3_C0CA_428C_59F8, 0x3FF3_C0CA_428C_59F8,
                        0x40F0_0000_1000_0000, 0x40F0_0000_1000_02AF,
                        0x3FF0_0000_0000_0000, 0x3FF0_0000_0000_0001,
                        0x3FF0_0000_1000_0000, 0x3FF0_0000_1000_0000,
                        0x4073_A28C_59D5_433B, 0x4073_A28C_59D5_433B,
                        0xBF89_4855_DA27_2863, 0xBF89_4855_DA27_2863]
    const Expected32 = [0x8000_0000_u32,
                        0xC146_0000, 0xC146_0000,
                        0x3F9E_0652, 0x3F9E_0652,
                        0x3F9E_0652, 0x3F9E_0652,
                        0x4780_0000, 0x4780_0001,
                        0x3F80_0000, 0x3F80_0000,
                        0x3F80_0000, 0x3F80_0001,
                        0x439D_1463, 0x439D_1463,
                        0xBC4A_42AF, 0xBC4A_42AF]
    let input = String.join("[-0.0, -12.375, -12375e-3, ",
                            "1.23456789012345, 123456789012345E-14, ",
                            "1.234567890123456, 1234567890123456e-15, ",
                            "65536.00390625, 65536.00390626, ",
                            "1.000000000000000111, 1.0000000000000001111, ",
                            "1.000000059604644775, 1.000000059604644776, ",
                            "3.141592653589793238e+002, 3.141592653589793238E+0002, ",
                            "-1.2345E-002, -1.2345e-0002]")

    var decoder:  Serialization.Decoder!{Serialization.Read.Json}
    var values64: Array!{f64}
    expect decoder.start(input.toSlice())
    expect decoder.readTypedContent(ref values64, #typeof(values64))
    expect decoder.end()
    Swag.require(values64.count == Expected64.count)
    for value, index in values64
    {
        Swag.require(cast #bit (u64, value) == Expected64[index])
    }

    var values32: [17] f32
    expect decoder.start(input.toSlice())
    expect decoder.readTypedContent(ref values32, #typeof(values32))
    expect decoder.end()
    for value, index in values32
    {
        Swag.require(cast #bit (u32, value) == Expected32[index])
    }
}

#test
{
    var payload: JsonStringPayload
    payload.text = "quote=\" slash=\\ controls=\b\f\n\r\t caf\u00E9 \U0001F642"

    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    var buffer:  ConcatBuffer
    expect encoder.writeAll(ref buffer, payload)
    Swag.require(buffer.toString() == "{\"text\":\"quote=\\\" slash=\\\\ controls=\\b\\f\\n\\r\\t caf\u00E9 \U0001F642\"}")

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let decoded = expect decoder.readAll!{JsonStringPayload}(unwrap buffer.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.text == payload.text)

    let escaped: String = #raw """{"text":"A\u00E9\uD83D\uDE42"}"""
    let unicode = expect decoder.readAll!{JsonStringPayload}(escaped.toSlice())
    defer Memory.delete(unicode)
    Swag.require(unicode.text == "A\u00E9\U0001F642")

    const InvalidEscape = "\r\n  {\"text\":\"1234567890123456\\q\"}"
    var errInvalidEscapeOutcome: Swag.Error
    catch CoreTests.readAndDelete!{JsonStringPayload, Serialization.Read.Json}(ref decoder, InvalidEscape) into errInvalidEscapeOutcome
    let errInvalidEscape = errInvalidEscapeOutcome.value()
    Swag.require(errInvalidEscape is Errors.SyntaxError)
    let invalidPosition = assume cast(*const Errors.SyntaxError, errInvalidEscape)
    Swag.require(invalidPosition.seek == 31 and invalidPosition.line == 2 and invalidPosition.col == 30)

    struct UnicodeFailure
    {
        suffix:    string
        bytesRead: u64
        message:   string
    }

    const Prefix     = "\r\n  {\"text\":\"\\u"
    const HexDigits  = "JSON Unicode escape needs four hexadecimal digits"
    const MissingLow = "JSON Unicode escape is missing the low surrogate"
    const InvalidUnicodeEscapes = [
        UnicodeFailure{"1", 1, HexDigits},
        UnicodeFailure{"12", 2, HexDigits},
        UnicodeFailure{"123", 3, HexDigits},
        UnicodeFailure{"G123\"}", 1, HexDigits},
        UnicodeFailure{"12G4\"}", 3, HexDigits},
        UnicodeFailure{"123G\"}", 4, HexDigits},
        UnicodeFailure{"DC00\"}", 4, "JSON Unicode escape contains an unpaired low surrogate"},
        UnicodeFailure{"D800", 4, MissingLow},
        UnicodeFailure{"D800\"}", 5, MissingLow},
        UnicodeFailure{"D800\\uDC0", 9, HexDigits},
        UnicodeFailure{"D800\\uG000\"}", 7, HexDigits},
        UnicodeFailure{"D800\\uDC0G\"}", 10, HexDigits},
        UnicodeFailure{"D800\\u0041\"}", 10, "JSON Unicode escape contains an invalid low surrogate"}]
    for invalid in InvalidUnicodeEscapes
    {
        let input = String.join(Prefix, invalid.suffix)
        var errorOutcome: Swag.Error
        catch CoreTests.readAndDelete!{JsonStringPayload, Serialization.Read.Json}(ref decoder, input.toSlice()) into errorOutcome
        let error = errorOutcome.value()
        Swag.require(error is Errors.SyntaxError, invalid.suffix)
        Swag.require(Errors.message(error) == invalid.message, invalid.suffix)
        let position = assume cast(*const Errors.SyntaxError, error)
        let seek     = Prefix.count + invalid.bytesRead
        Swag.require(position.seek == seek and position.line == 2 and position.col == seek - 1, invalid.suffix)
    }
}

// The writer escapes control bytes without losing them, while the reader rejects raw controls.
#test
{
    let payload = JsonStringPayload{text: "\x00\x01\x0B\x1F"}
    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    var buffer:  ConcatBuffer
    expect encoder.writeAll(ref buffer, payload)
    Swag.require(buffer.toString() == "{\"text\":\"\\u0000\\u0001\\u000B\\u001F\"}")

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let decoded = expect decoder.readAll!{JsonStringPayload}(unwrap buffer.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.text == payload.text)

    let rawControl = "{\"text\":\"before\x01after\"}"
    requireError(try CoreTests.readAndDelete!{JsonStringPayload, Serialization.Read.Json}(ref decoder, cast([..] const u8, rawControl)), Errors.SyntaxError)
}

// Every escaped lane is written in order, even when a group spans a block edge.
#test
{
    const Dense = "\"\\\x00\t\b\f\n\r\"\\\x01\x0B\x1F\"\\\n\x00"
    const DenseWire = #raw """\"\\\u0000\t\b\f\n\r\"\\\u0001\u000B\u001F\"\\\n\u0000"""
    const Sparse = "\"x\\y"
    const SparseWire = #raw """\"x\\y"""
    const Utf8  = "\u00E9\u20AC\U0001F642"
    const Plain = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.~"
    const Tail  = "\\\x00"
    const TailWire = #raw """\\\u0000"}"""
    let gap = Plain[7 until 49]
    var decoder: Serialization.Decoder!{Serialization.Read.Json}

    for boundary in [15_u64, 16, 17, 31, 32, 33, 63, 64, 65]
    {
        let prefix   = Plain[until boundary]
        let payload  = JsonStringPayload{text: String.join(prefix, Dense, gap, Sparse, Utf8, Dense, prefix, Tail)}
        let expected = String.join("{\"text\":\"", prefix, DenseWire, gap, SparseWire, Utf8, DenseWire, prefix, TailWire)

        var encoder: Serialization.Encoder!{Serialization.Write.Json}
        var output:  ConcatBuffer
        output.setBucketSize(11)
        expect encoder.writeAll(ref output, payload)
        let wire = output.toString()
        Swag.require(Slice.equals(wire.toSlice(), expected.toSlice()))

        let decoded = expect decoder.readAll!{JsonStringPayload}(wire.toSlice())
        defer Memory.delete(decoded)
        Swag.require(Slice.equals(decoded.text.toSlice(), payload.text.toSlice()))
    }

    // The raw control is in the last lane after the initial 16-byte probe.
    const ObjectPrefix = "\r\n  {\"text\":\""
    let prefix  = Plain[until 47]
    let invalid = String.join(ObjectPrefix, prefix, "\x01after\"}")
    var outcome: Swag.Error
    catch CoreTests.readAndDelete!{JsonStringPayload, Serialization.Read.Json}(ref decoder, invalid.toSlice()) into outcome
    let error = outcome.value()
    Swag.require(error is Errors.SyntaxError)
    Swag.require(Errors.message(error) == "JSON string contains an unescaped control character")
    let position = assume cast(*const Errors.SyntaxError, error)
    let seek     = ObjectPrefix.count + prefix.count + 1
    Swag.require(position.seek == seek and position.line == 2 and position.col == seek - 1)
}

// Handwritten escapes adjacent to a long plain span decode in the original byte order.
#test
{
    struct Payload
    {
        text:   String
        nested: JsonStringPayload
    }

    const Escapes = #raw """\/\n\u0041\u0000\u00e9\u20aC\uD7fF\uE000\uFfFf\uD800\uDc00\uDbFf\uDfFf\uD83D\uDE42"""
    const Decoded = "/\nA\x00\u00E9\u20AC\uD7FF\uE000\uFFFF\U00010000\U0010FFFF\U0001F642"
    const Tail    = "\u00E9Z"
    var plain: ConcatBuffer
    for _ in 26
    {
        plain.addBytes("0123456789")
    }

    let source = plain.toString()
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    for boundary in [255_u64, 256, 257]
    {
        let prefix   = source[until boundary]
        let input    = String.join("{\"unknown\":[\"", prefix, "\",\"", Escapes, "\"],\"nested\":{\"text\":\"", prefix, "\"},\"text\":\"", prefix, Escapes, Tail, "\"}")
        let expected = String.join(prefix, Decoded, Tail)
        let decoded  = expect decoder.readAll!{Payload}(input.toSlice())
        defer Memory.delete(decoded)
        Swag.require(Slice.equals(decoded.text.toSlice(), expected.toSlice()))
        Swag.require(decoded.nested.text == prefix)
    }
}

#test
{
    const InvalidJson = [
        "{\"id\":1,\"id\":2}",
        "{\"id\":1,\"\\u0069d\":2}",
        "{\"\\u0069d\":1,\"id\":2}",
        "{\"\\u0069d\":1,\"i\\u0064\":2}",
        "{\"\":1,\"\":2}",
        "{\"id\":01}",
        "{\"id\":1,}",
        "{\"id\":1} trailing",
        "{\"counts\":[1 2]}",
        "{\"counts\":[1,]}",
        "{\"active\":truth}",
        "{\"unknown\":01}",
        "{\"unknown\":-}",
        "{\"unknown\":.5}",
        "{\"unknown\":1.}",
        "{\"unknown\":1e+}",
        "{\"unknown\":truex}",
        "{\"unknown\":\"skipped\\uD800\"}",
        "{\"unknown\":{\"x\":1,\"\\u0078\":2}}",
        "{\"unknown\" 1,\"id\":2}",
        "{\"unknown\":1\f,\"id\":2}"]

    for input in InvalidJson
    {
        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        requireError(try CoreTests.readAndDelete!{JsonPayload, Serialization.Read.Json}(ref decoder, cast([..] const u8, input)))
    }
}

// Unknown numbers are validated as JSON syntax without converting them to a native type.
#test
{
    struct KnownField
    {
        tail: u32
    }

    alias Decoder = Serialization.Decoder!{Serialization.Read.Json}
    const Prefix = "\r\n{\"unknown\":"
    const Tail   = ", \"tail\":97}"
    const Digits = "1234567890123456789012345678901234567890123456789012345678901234567890"

    func rejectNumber(decoder: *Decoder, token: string, consumed: u64, message: string)
    {
        for suffix in [Tail, ""]
        {
            let input = String.join(Prefix, token, suffix)
            var outcome: Swag.Error
            catch CoreTests.readAndDelete!{KnownField, Serialization.Read.Json}(decoder, input.toSlice()) into outcome
            let error = outcome.value()
            Swag.require(error is Errors.SyntaxError, token)
            Swag.require(Errors.message(error) == message, token)
            let position = assume cast(*const Errors.SyntaxError, error)
            let seek     = Prefix.count + consumed
            Swag.require(position.seek == seek and position.line == 2 and position.col == seek - 1, token)
        }
    }

    var decoder: Decoder
    for mode in [Serialization.DecoderFlags.None, .IgnoreStructFieldError]
    {
        decoder.flags = mode
        for length in [7_u64, 8, 9, 15, 16, 17, 31, 32, 33, 65]
        {
            let digits  = Digits[until length]
            let input   = String.join(Prefix, "-", digits, ".", digits, "e+", digits, Tail)
            let decoded = expect decoder.readAll!{KnownField}(input.toSlice())
            defer Memory.delete(decoded)
            Swag.require(decoded.tail == 97)
        }

        let digits = Digits[until 33]
        let point  = String.join(digits, ".")
        rejectNumber(ref decoder, point, point.count, "JSON number is missing digits after its decimal point")
        for exponent in ["e", "e+"]
        {
            let token = String.join(digits, ".", digits, exponent)
            rejectNumber(ref decoder, token, token.count, "JSON number is missing exponent digits")
        }

        let leadingZero = String.join("-0", digits)
        rejectNumber(ref decoder, leadingZero, 2, "JSON number has a leading zero")
    }
}

#test
{
    const InvalidUtf8: [12] u8 = [0x7B, 0x22, 0x74, 0x65, 0x78, 0x74, 0x22, 0x3A, 0x22, 0xFF, 0x22, 0x7D]
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    requireError(try CoreTests.readAndDelete!{JsonStringPayload, Serialization.Read.Json}(ref decoder, InvalidUtf8), Errors.SyntaxError)
}

#test
{
    const InvalidUtf8: [1] u8 = [0xFF]
    let value = JsonStringPayload{text: Swag.makeString(ref InvalidUtf8[0], InvalidUtf8.count)}

    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    var output:  ConcatBuffer
    output.setBucketSize(4)
    output.addBytes("prefix")
    requireError(try encoder.writeAll(ref output, value), Errors.SerializationError)
    Swag.require(output.toString() == "prefix")
    expect encoder.writeAll(ref output, JsonStringPayload{text: "good"})
    Swag.require(output.toString() == "prefix{\"text\":\"good\"}")
}

// A direct read releases the previously owned string only when it has a replacement.
#test
{
    var allocation: JsonOldTextAllocator
    var text:       String
    text.allocator = ref allocation
    text.reserve(allocation.storage.count)
    text.append("previous")

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    expect decoder.start("false")
    requireError(try decoder.readTypedContent(ref text, String), Errors.SyntaxError)
    Swag.require(text == "previous" and not allocation.released)

    expect decoder.start("\r\n  \"1234567890123456\\")
    var escapeOutcome: Swag.Error
    catch decoder.readTypedContent(ref text, String) into escapeOutcome
    let escapeError = escapeOutcome.value()
    Swag.require(escapeError is Errors.SyntaxError)
    let escapePosition = assume cast(*const Errors.SyntaxError, escapeError)
    Swag.require(escapePosition.seek == 22 and escapePosition.line == 2 and escapePosition.col == 21)
    Swag.require(text == "previous" and not allocation.released)

    expect decoder.start("\"replacement\"")
    expect decoder.readTypedContent(ref text, String)
    expect decoder.end()
    Swag.require(text == "replacement")
    Swag.require(allocation.released)
}

// A newly read array element receives its declared defaults for missing members.
#test
{
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    var items:   Array!{JsonDefaultItem}
    expect decoder.start("[{}, {\"valid\":false}]")
    expect decoder.readTypedContent(ref items, #typeof(items))
    expect decoder.end()
    Swag.require(items.count == 2)
    Swag.require(items[0].count == 27 and items[0].valid)
    Swag.require(items[1].count == 27 and not items[1].valid)
}

// Escaped keys stay addressable as their storage grows and share identity with plain keys.
#test
{
    var source: ConcatBuffer
    source.addBytes("\"\\u0069d\":37")
    for index in 64
    {
        source.addBytes(Format.toString(",\"\\u0061LongEscapedProperty%\":%", index, index))
    }

    source.addBytes(",\"\\u006Eame\":\"done\"")
    let fields = source.toString()

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let valid   = Format.toString("{%}", fields)
    let decoded = expect decoder.readAll!{JsonPayload}(valid.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.id == 37 and decoded.name == "done")

    let duplicate = Format.toString("{%,\"id\":99}", fields)
    requireError(try CoreTests.readAndDelete!{JsonPayload, Serialization.Read.Json}(ref decoder, duplicate.toSlice()), Errors.SyntaxError)
}

// Nested objects reuse the index of the outermost one: an object above the linear search limit
// finds its properties by name, an escaped name matches, and a duplicate fails where it ends.
#test
{
    var unknown: String
    for index in 20
    {
        unknown.append(Format.toString("\"u%\":%,", index, index))
    }

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let large   = Format.toString("{\"pair\":{%\"y\":-2,\"\\u0078\":3},\"id\":5}", unknown)
    let decoded = expect decoder.readAll!{JsonPayload}(large.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.id == 5 and decoded.pair.x == 3 and decoded.pair.y == -2)

    // In each input the repeated name is the one given -1, and the error follows its quote.
    let duplicates = [Format.toString("{\"id\":5,\"pair\":{%\"u3\":-1}}", unknown),
                      Format.toString("{\"id\":5,\"pair\":{\"x\":%,\"u3\":1,\"u3\":-1}}", 1)]
    for input in duplicates
    {
        var outcome: Swag.Error
        catch CoreTests.readAndDelete!{JsonPayload, Serialization.Read.Json}(ref decoder, input.toSlice()) into outcome
        let error = outcome.value()
        Swag.require(error is Errors.SyntaxError)
        Swag.require(Errors.message(error) == "JSON object contains a duplicate property")
        let syntax = assume cast(*const Errors.SyntaxError, error)
        Swag.require(syntax.seek == input.indexOf(":-1"), input.toString())
    }
}

// A direct read of an invalid array preserves the contents of the destination.
#test
{
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    var values:  Array!{u8}
    values.add([42_u8, 43, 44])

    var blanks: String
    for _ in 65
    {
        blanks.append(" \t\r\n")
    }

    let verticalTab = Format.toString("[1,%\v%2]", blanks, blanks)
    let formFeed    = Format.toString("[1,%\f%2]", blanks, blanks)
    let invalid     = ["[1,256]", "[1 2]", "[1,,2]", "[1,]", "[1,2", "[1.2]", "[01]", verticalTab.toString(), formFeed.toString()]
    for input in invalid
    {
        expect decoder.start(input)
        var outcome: Swag.Error
        catch decoder.readTypedContent(ref values, #typeof(values)) into outcome
        Swag.require(outcome.value() is Errors.SyntaxError, input)
        Swag.require(Slice.equals(values.toSlice(), [42, 43, 44]), input)
    }

    let padded = Format.toString("%[3%,%5]%", blanks, blanks, blanks, blanks)
    expect decoder.start(padded)
    expect decoder.readTypedContent(ref values, #typeof(values))
    expect decoder.end()
    Swag.require(Slice.equals(values.toSlice(), [3, 5]))
}

// A fixed-size array commits only after validating its length and closing bracket.
#test
{
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    var values:  [2] u16 = [42, 43]
    for input in ["[1]", "[1,2,3]", "[1,2,]", "[1,2"]
    {
        expect decoder.start(input)
        var outcome: Swag.Error
        catch decoder.readTypedContent(ref values, #typeof(values)) into outcome
        Swag.require(outcome.value() is Errors.SyntaxError, input)
        Swag.require(Slice.equals(values, [42_u16, 43]), input)
    }

    expect decoder.start("[1,2]")
    expect decoder.readTypedContent(ref values, #typeof(values))
    expect decoder.end()
    Swag.require(Slice.equals(values, [1_u16, 2]))
}

// Float arrays commit only after validating their numbers and the entire array.
#test
{
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    var dynamic: Array!{f64}
    dynamic.add([42.25_f64, -13.5, 64.0])
    for input in ["[0.5,-1e309]", "[0.5,1e+]", "[0.5,null]", "[0.5,2.5,]", "[0.5,2.5"]
    {
        expect decoder.start(input)
        var outcome: Swag.Error
        catch decoder.readTypedContent(ref dynamic, #typeof(dynamic)) into outcome
        Swag.require(outcome.value() is Errors.SyntaxError, input)
        Swag.require(Slice.equals(dynamic.toSlice(), [42.25_f64, -13.5, 64.0]), input)
    }

    expect decoder.start("[2.5e+1,-0]")
    expect decoder.readTypedContent(ref dynamic, #typeof(dynamic))
    expect decoder.end()
    Swag.require(dynamic.count == 2 and dynamic[0] == 25)
    Swag.require(cast #bit (u64, dynamic[1]) == 0x8000000000000000_u64)

    var fixed: [2] f32 = [6.25, 7.5]
    for input in ["[0.5,1.25e]", "[0.5,null]", "[0.5]", "[0.5,1.25,4]", "[0.5,1.25"]
    {
        expect decoder.start(input)
        var outcome: Swag.Error
        catch decoder.readTypedContent(ref fixed, #typeof(fixed)) into outcome
        Swag.require(outcome.value() is Errors.SyntaxError, input)
        Swag.require(Slice.equals(fixed, [6.25_f32, 7.5]), input)
    }

    expect decoder.start("\r\n  [2.5, -1.25E+039]")
    var overflow: Swag.Error
    catch decoder.readTypedContent(ref fixed, #typeof(fixed)) into overflow
    let error = overflow.value()
    Swag.require(error is Errors.SyntaxError)
    let position = assume cast(*const Errors.SyntaxError, error)
    Swag.require(position.seek == 20 and position.line == 2 and position.col == 19)
    Swag.require(Errors.message(error) == "JSON number cannot be represented as [[f32]]")
    Swag.require(Slice.equals(fixed, [6.25_f32, 7.5]))

    expect decoder.start("[-0e+5,1.25E+2]")
    expect decoder.readTypedContent(ref fixed, #typeof(fixed))
    expect decoder.end()
    Swag.require(cast #bit (u32, fixed[0]) == 0x80000000_u32 and fixed[1] == 125)
}

// A recoverable element error leaves the enclosing object ready for the next field.
#test
{
    struct Fields
    {
        flags: Array!{bool}
        fixed: [3] bool
        tail:  u32
    }

    const Input = #raw """{"flags":[true,"invalid",false],"fixed":[true,null,false],"tail":97}"""
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    requireError(try CoreTests.readAndDelete!{Fields, Serialization.Read.Json}(ref decoder, Input), Errors.SyntaxError)

    decoder.flags |= .IgnoreStructFieldError
    let decoded = expect decoder.readAll!{Fields}(Input)
    defer Memory.delete(decoded)
    Swag.require(decoded.flags.isEmpty() and Slice.equals(decoded.fixed, [false, false, false]))
    Swag.require(decoded.tail == 97)
}

// Boolean sequences have the same delimiters and indentation as other primitive arrays.
#test
{
    struct Flags
    {
        values: Array!{bool}
        fixed:  [2] bool
        empty:  Array!{bool}
    }

    const Compact = #raw """{"values":[true,false,true],"fixed":[false,true],"empty":[]}"""
    const Pretty = "{\n  \"values\": [\n    true,\n    false,\n    true\n  ],\n  \"fixed\": [\n    false,\n    true\n  ],\n  \"empty\": [\n  ]\n}"
    var payload: Flags
    payload.values.add([true, false, true])
    payload.fixed = [false, true]

    for blanks in [false, true]
    {
        var output: ConcatBuffer
        output.setBucketSize(5)
        var encoder: Serialization.Encoder!{Serialization.Write.Json}
        encoder.serializer.options.saveBlanks  = blanks
        encoder.serializer.options.indentLevel = 2
        expect encoder.writeAll(ref output, payload)
        Swag.require(output.toString() == (blanks ? Pretty : Compact))
    }
}

// Direct Boolean arrays commit only after the values and the closing bracket are valid.
#test
{
    const Original: [3] bool = [false, true, false]
    const Expected: [3] bool = [true, false, true]
    const Valid              = "\r\n [true,\tfalse,\ntrue ]"
    const WrongType          = "[true,\"false\",true]"
    const WrongLiteral       = "[true,falsx,true]"
    const TrailingComma      = "[true,false,true,]"
    const Truncated          = "[true,false,true"
    var decoder: Serialization.Decoder!{Serialization.Read.Json}

    var dynamic: Array!{bool}
    dynamic.add(Original)
    expect decoder.start(Valid)
    expect decoder.readTypedContent(ref dynamic, #typeof(dynamic))
    expect decoder.end()
    Swag.require(Slice.equals(dynamic.toSlice(), Expected))

    expect decoder.start("[]")
    expect decoder.readTypedContent(ref dynamic, #typeof(dynamic))
    expect decoder.end()
    Swag.require(dynamic.isEmpty())

    var fixed = Original
    expect decoder.start(Valid)
    expect decoder.readTypedContent(ref fixed, #typeof(fixed))
    expect decoder.end()
    Swag.require(Slice.equals(fixed, Expected))

    for input in [WrongType, WrongLiteral, TrailingComma, Truncated]
    {
        dynamic.clear()
        dynamic.add(Original)
        expect decoder.start(input)
        var outcome: Swag.Error
        catch decoder.readTypedContent(ref dynamic, #typeof(dynamic)) into outcome
        Swag.check(outcome.value() is Errors.SyntaxError, input)
        Swag.check(Slice.equals(dynamic.toSlice(), Original), input)
    }

    for input in [WrongType, WrongLiteral, TrailingComma, Truncated, "[true,false]", "[true,false,true,false]"]
    {
        fixed = Original
        expect decoder.start(input)
        var outcome: Swag.Error
        catch decoder.readTypedContent(ref fixed, #typeof(fixed)) into outcome
        Swag.check(outcome.value() is Errors.SyntaxError, input)
        Swag.check(Slice.equals(fixed, Original), input)
    }
}

// Large indexed Boolean arrays decode in order and recover when a reused field changes shape.
#test
{
    const FixedCount = 33

    struct Fields
    {
        fixed:  [FixedCount] bool
        values: Array!{bool}
        tail:   u32
    }

    func tokens(values: [..] const bool, separator: string)->String
    {
        var result: String
        for value, index in values
        {
            if index
            {
                result.append(separator)
            }

            result.append(value ? "true" : "false")
        }

        return result
    }

    var values: [FixedCount + 2] bool
    for ref value, index in values
    {
        deref value = index % 7 < 2 or index % 11 == 5
    }

    let fixed = values[2 to]
    var result:  Fields
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    for separator in [",", " ,\r\n\t "]
    {
        let input = String.join("{\"values\":[", tokens(values, separator), "],\"tail\":97,\"fixed\":[", tokens(fixed, separator), "]}")
        expect decoder.start(input.toSlice())
        expect decoder.readTypedContent(ref result, Fields)
        expect decoder.end()
        Swag.require(Slice.equals(result.values.toSlice(), values))
        Swag.require(Slice.equals(result.fixed, fixed) and result.tail == 97)
    }

    // Both earlier ranges become unusable: a mixed dynamic array and a short fixed array.
    let mixed = String.join(tokens(values[until values.count - 1], ","), ",null")
    let short = tokens(fixed[until FixedCount - 1], ",")
    let input = String.join("{\"values\":[", mixed, "],\"fixed\":[", short, "],\"tail\":113}")
    decoder.flags |= .IgnoreStructFieldError
    expect decoder.start(input.toSlice())
    expect decoder.readTypedContent(ref result, Fields)
    expect decoder.end()
    var defaults: [FixedCount] bool
    Swag.require(result.values.isEmpty() and Slice.equals(result.fixed, defaults) and result.tail == 113)
}

// Nested ranges are reused within one document, including during reordered reflected reads.
#test
{
    struct Branch
    {
        pair:  JsonPair
        label: String
    }

    struct Tree
    {
        left:  Array!{Branch}
        right: Branch
        tail:  u32
    }

    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    for input in [
        #raw """{"tail":97,"right":{"pair":{"y":5,"x":4},"label":"right"},"left":[{"pair":{"x":2,"y":3},"unknown":[[[0]]]}]}""",
        #raw """ { "left" : [ { "pair" : { "x" : 2, "y" : 3 } } ], "right" : { "label" : "right", "pair" : {"x":4,"y":5} }, "tail":97 } """]
    {
        let tree = expect decoder.readAll!{Tree}(input)
        defer Memory.delete(tree)
        Swag.require(tree.left.count == 1 and tree.left[0].pair.x == 2 and tree.left[0].pair.y == 3)
        Swag.require(tree.right.label == "right" and tree.right.pair.x == 4 and tree.right.pair.y == 5)
        Swag.require(tree.tail == 97)
    }

    // Unknown nested objects still validate decoded property names.
    const Invalid = #raw """{"left":[{"pair":{"x":2,"y":3},"unknown":[{"z":0,"\u007a":1}]}],"tail":97}"""
    requireError(try CoreTests.readAndDelete!{Tree, Serialization.Read.Json}(ref decoder, Invalid), Errors.SyntaxError)
}

// A scalar prefix leaves the nested values of an indexed array available for typed reads.
#test
{
    alias Rows = Array!{Array!{u32}}

    struct Branch
    {
        rows: Rows
        pair: JsonPair
    }

    const Input = #raw """{"mixed":[true, false, null, 17, -2.5, {"pair":{"y":2,"x":1},"rows":[[31,32],[33]]}, [[4,5],[6]]], "tail":97}"""
    let mixed     = TypeValue{name: "mixed"}
    let tailField = TypeValue{name: "tail", pointedType: #typeof(u32)}
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    expect decoder.start(Input)
    expect decoder.serializer.beginObject()
    Swag.require(expect decoder.serializer.beginElement(mixed))
    var count = 0_u64
    Swag.require(not (expect decoder.serializer.beginSequence(null, null, ref count)))

    var yes, no:  bool
    var none:     String = "old"
    var integer:  s32
    var fraction: f64
    var branch:   Branch
    var matrix:   Rows
    expect decoder.readTypedContent(ref yes, bool)
    expect decoder.readTypedContent(ref no, bool)
    expect decoder.readTypedContent(ref none, String)
    expect decoder.readTypedContent(ref integer, s32)
    expect decoder.readTypedContent(ref fraction, f64)
    expect decoder.readTypedContent(ref branch, Branch)
    expect decoder.readTypedContent(ref matrix, Rows)
    expect decoder.serializer.endSequence()
    expect decoder.serializer.endElement(mixed)

    var tail: u32
    expect decoder.readTypeValue(tailField, ref tail)
    expect decoder.serializer.endSection()
    expect decoder.end()
    Swag.require(yes and not no and none.isEmpty() and integer == 17 and fraction == -2.5)
    Swag.require(branch.pair.x == 1 and branch.pair.y == 2 and branch.rows.count == 2)
    Swag.require(Slice.equals(branch.rows[0].toSlice(), [31_u32, 32]))
    Swag.require(Slice.equals(branch.rows[1].toSlice(), [33_u32]))
    Swag.require(matrix.count == 2 and Slice.equals(matrix[0].toSlice(), [4_u32, 5]))
    Swag.require(Slice.equals(matrix[1].toSlice(), [6_u32]) and tail == 97)
}

// Indexed arrays preserve lexical errors and the nesting limit after a scalar prefix.
#test
{
    struct KnownField
    {
        tail: u32
    }

    struct ArrayFailure
    {
        token:   string
        read:    u64
        message: string
    }

    alias Decoder = Serialization.Decoder!{Serialization.Read.Json}
    const Prefix       = "\r\n{\"mixed\":[true, false, null, 17, "
    const Tail         = ", \"tail\":97}"
    const LiteralError = "JSON literal is malformed"
    const DepthError   = "JSON nesting is too deep"
    const Failures     = [ArrayFailure{"truth", 4, LiteralError},
                          ArrayFailure{"nulX", 4, LiteralError},
                          ArrayFailure{"", 0, "JSON array has a trailing comma"}]

    func reject(decoder: *Decoder, input: string, seek: u64, message: string)
    {
        var outcome: Swag.Error
        catch CoreTests.readAndDelete!{KnownField, Serialization.Read.Json}(decoder, input) into outcome
        let error = outcome.value()
        Swag.require(error is Errors.SyntaxError and Errors.message(error) == message, input)
        let position = assume cast(*const Errors.SyntaxError, error)
        Swag.require(position.seek == seek and position.line == 2 and position.col == seek - 1, input)
    }

    var decoder: Decoder
    for failure in Failures
    {
        let input = String.join(Prefix, failure.token, "]", Tail)
        reject(ref decoder, input, Prefix.count + failure.read, failure.message)
    }

    // The object and 62 non-empty array levels fit; the next value would exceed the limit.
    for levels in [62_u64, 63]
    {
        var input: String = Prefix
        for _ in levels - 1
        {
            input.append("[")
        }

        let leaf = input.count
        input.append("true")
        for _ in levels
        {
            input.append("]")
        }

        input.append(Tail)
        if levels == 62
        {
            let decoded = expect decoder.readAll!{KnownField}(input.toSlice())
            defer Memory.delete(decoded)
            Swag.require(decoded.tail == 97)
        }
        else
        {
            reject(ref decoder, input, leaf, DepthError)
        }
    }
}

// A number that no member is worth does not stay in the value of the caller, and type information gives an enum without zero its
// first member.
#test
{
    enum Color: u8 { Red = 5, Green }

    struct Record
    {
        state: Color     = .Green
        many:  [2] Color = [.Green, .Green]
    }

    var texts: [2] string = ["{\"state\":9}", "{\"many\":[9,9]}"]
    for text in texts
    {
        var payload: Record
        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        expect decoder.start(cast([..] const u8, text))
        requireError(try decoder.readTypedContent(ref payload, Record))
        Swag.require(payload.state == .Red or payload.state == .Green)
        Swag.require(payload.many[0] == .Red or payload.many[0] == .Green)
    }

    var color: Color
    color = .Green
    Reflection.reset(ref color, Color)
    Swag.require(color == .Red)
}
