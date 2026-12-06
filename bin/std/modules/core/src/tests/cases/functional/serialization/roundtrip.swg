#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

struct RoundTripInner
{
    name:  String
    value: f64
}

struct RoundTripOuter
{
    text:  String
    empty: String
    small: s8
    big:   u64
    neg:   s64
    tiny:  f32
    huge:  f64
    flag:  bool
    items: Array!{RoundTripInner}
    none:  Array!{s32}
    fixed: [2] RoundTripInner
    runes: rune
}

func makeRoundTrip()->RoundTripOuter
{
    var result: #returntype
    result.text  = "quote\" back\\ nl\n tab\t cr\r ctl\x01 del\x7F é € 😀 </tag>"
    result.small = -128
    result.big   = Swag.U64.Max
    result.neg   = Swag.S64.Min
    result.tiny  = 1.0e-38
    result.huge  = 1.7976931348623157e308
    result.flag  = true
    result.items.add(RoundTripInner{"a", -0.5})
    result.items.add(RoundTripInner{"", 123456789.125})
    result.fixed[1].name = "last"
    result.runes         = '😀'
    return result
}

func sameRoundTrip(a, b: RoundTripOuter)->bool
{
    return a.text == b.text and
           b.empty.isEmpty() and
           a.small == b.small and
           a.big == b.big and
           a.neg == b.neg and
           a.tiny == b.tiny and
           a.huge == b.huge and
           a.flag == b.flag and
           b.items.count == 2 and
           b.items[0].name == "a" and
           b.items[0].value == -0.5 and
           b.items[1].name == "" and
           b.items[1].value == 123456789.125 and
           b.none.isEmpty() and
           b.fixed[1].name == "last" and
           a.runes == b.runes
}

// JSON, compact or indented, carries escapes, control characters, astral runes, integer extremes,
// and subnormal floats unchanged.
#test
{
    let source = makeRoundTrip()
    for blanks in [false, true]
    {
        var encoder: Serialization.Encoder!{Serialization.Write.Json}
        encoder.serializer.options.saveBlanks = blanks
        var buffer: ConcatBuffer
        expect encoder.writeAll(ref buffer, source)
        let json = buffer.toString()

        var decoder: Serialization.Decoder!{Serialization.Read.Json}
        let decoded = expect decoder.readAll!{RoundTripOuter}(json.toSlice())
        defer Memory.delete(decoded)
        Swag.require(sameRoundTrip(source, deref decoded))
    }
}

// The shortest floating-point wire keeps its notation thresholds and binary precision.
#test
{
    func checkFloatWire!{Writer, Reader}(expected: string)
    {
        struct Floats
        {
            doubles: [9] f64
            singles: [3] f32
            tail:    u32
        }

        var source: Floats
        source.doubles = [0.0001_f64, 0.00001, 100000, 999999, 1000000,
                          cast #bit (f64, 0x8000_0000_0000_0000_u64),
                          Swag.F64.Max, Swag.F64.MinNormal, cast #bit (f64, 1_u64)]
        source.singles = [0.1_f32, 0.0001, Swag.F32.Max]
        source.tail    = 37
        var output:  ConcatBuffer
        var encoder: Serialization.Encoder!{Writer}
        output.setBucketSize(11)
        expect encoder.writeAll(ref output, source)
        let wire = output.toString()
        Swag.check(wire == expected, wire)

        var decoder: Serialization.Decoder!{Reader}
        let decoded = expect decoder.readAll!{Floats}(wire.toSlice())
        defer Memory.delete(decoded)
        for value, index in source.doubles
        {
            Swag.require(cast #bit (u64, decoded.doubles[index]) == cast #bit (u64, value))
        }

        for value, index in source.singles
        {
            Swag.require(cast #bit (u32, decoded.singles[index]) == cast #bit (u32, value))
        }

        Swag.require(decoded.tail == source.tail)
    }

    let json = String.join("{\"doubles\":[0.0001,1e-05,100000,999999,1e+06,-0,",
                           "1.7976931348623157e+308,2.2250738585072014e-308,5e-324],",
                           "\"singles\":[0.10000000149011612,9.999999747378752e-05,3.4028234663852886e+38],\"tail\":37}")
    let xml = String.join("<root><doubles>0.0001 1e-05 100000 999999 1e+06 -0 ",
                          "1.7976931348623157e+308 2.2250738585072014e-308 5e-324</doubles>",
                          "<singles>0.10000000149011612 9.999999747378752e-05 3.4028234663852886e+38</singles>",
                          "<tail>37</tail></root>")
    checkFloatWire!{Serialization.Write.Json, Serialization.Read.Json}(json)
    checkFloatWire!{Serialization.Write.Xml, Serialization.Read.Xml}(xml)
}

// TagBin carries the same values unchanged.
#test
{
    let source = makeRoundTrip()
    var buffer:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.TagBin}
    expect encoder.writeAll(ref buffer, source)
    let bytes = buffer.toString()

    var decoder: Serialization.Decoder!{Serialization.Read.TagBin}
    let decoded = expect decoder.readAll!{RoundTripOuter}(bytes.toSlice())
    defer Memory.delete(decoded)
    Swag.require(sameRoundTrip(source, deref decoded))
}

enum RoundTripLabel: string
{
    Plain   = "ready"
    Escaped = "<x>&\" cliché"
}

#[Serialization.Final]
struct RoundTripLabelRecord
{
    label: RoundTripLabel = .Plain
    index: u32
}

func checkRoundTripStringEnum!{Writer, Reader}(expected: string = "")
{
    let source = RoundTripLabelRecord{label: .Escaped, index: 11}
    var buffer: ConcatBuffer
    var writer: Serialization.Encoder!{Writer}
    catch writer.writeAll(ref buffer, source) as e
    {
        Swag.check(false, Errors.message(e))
        return
    }

    let wire = buffer.toString()
    if expected.count
    {
        Swag.check(wire == expected, wire)
    }

    var reader: Serialization.Decoder!{Reader}
    let decoded = catch reader.readAll!{RoundTripLabelRecord}(wire.toSlice()) as e
    {
        Swag.check(false, Errors.message(e))
        return
    }

    defer Memory.delete(decoded)
    Swag.require(decoded.label == .Escaped and decoded.index == 11)
}

// A string-backed enum uses its declared text value on the wire.
#test
{
    const Expected = #raw """{"label":"<x>&\" cliché","index":11}"""
    checkRoundTripStringEnum!{Serialization.Write.Json, Serialization.Read.Json}(Expected)
}

#test
{
    const Expected = "<root><label>&lt;x&gt;&amp;&quot; cliché</label><index>11</index></root>"
    checkRoundTripStringEnum!{Serialization.Write.Xml, Serialization.Read.Xml}(Expected)
}

#test
{
    checkRoundTripStringEnum!{Serialization.Write.TagBin, Serialization.Read.TagBin}()
}

const RoundTripF32OverflowMidpoint = "340282356779733661637539395458142568448"

func checkRoundTripF32Limit!{S}(token: string, finite: bool, expected: u32)
{
    var scalarInput, arrayInput: String
    #static if S == Serialization.Read.Json
    {
        scalarInput = token
        arrayInput  = String.join("[1.25,", token, ",2.5]")
    }
    else
    {
        scalarInput = String.join("<value>", token, "</value>")
        arrayInput  = String.join("<values>1.25 ", token, " 2.5</values>")
    }

    var decoder: Serialization.Decoder!{S}
    var scalar:  f32
    expect decoder.start(scalarInput.toSlice())
    var scalarError: Swag.Error
    catch decoder.readTypedContent(ref scalar, f32) into scalarError
    if not scalarError.value()
    {
        expect decoder.end()
    }

    if finite
    {
        Swag.check(scalarError.value() == null and cast #bit (u32, scalar) == expected, scalarInput)
    }
    else
    {
        Swag.check(scalarError.value() is Errors.SyntaxError, scalarInput)
    }

    const Original = [6.25_f32, 7.5]
    var values: Array!{f32}
    values.add(Original)
    expect decoder.start(arrayInput.toSlice())
    var arrayError: Swag.Error
    catch decoder.readTypedContent(ref values, #typeof(values)) into arrayError
    if not arrayError.value()
    {
        expect decoder.end()
    }

    if finite
    {
        Swag.check(arrayError.value() == null and
                   values.count == 3 and
                   values[0] == 1.25 and
                   cast #bit (u32, values[1]) == expected and
                   values[2] == 2.5,
                   arrayInput)
    }
    else
    {
        Swag.check(arrayError.value() is Errors.SyntaxError, arrayInput)
        Swag.check(Slice.equals(values.toSlice(), Original), arrayInput)
    }
}

// A decimal may be larger than the last finite f32 and still round to it.
#test
{
    struct Boundary
    {
        magnitude: string
        finite:    bool
    }

    // The three integers round to the same f64, so the original digits decide the f32 result.
    const Cases = [Boundary{"3.4028235e38", true},
                   Boundary{"340282356779733661637539395458142568447", true},
                   Boundary{RoundTripF32OverflowMidpoint, false},
                   Boundary{"340282356779733661637539395458142568449", false}]
    for item in Cases
    {
        for negative in [false, true]
        {
            let token    = String.join(negative ? "-" : "", item.magnitude)
            let expected = negative ? 0xFF7F_FFFF_u32 : 0x7F7F_FFFF_u32
            checkRoundTripF32Limit!{Serialization.Read.Json}(token, item.finite, expected)
            checkRoundTripF32Limit!{Serialization.Read.Xml}(token, item.finite, expected)
        }
    }
}

// Scalar float fields share exact rounding across short and long decimal spellings.
#test
{
    func checkScalarFloats!{S}()
    {
        struct Fields
        {
            single: f32
            double: f64
            tail:   u32
        }

        struct Number
        {
            token:  string
            bits32: u32
            bits64: u64
        }

        const Json     = S == Serialization.Read.Json
        const Invalid  = Json ? "1.25e+X" : "<value>1.25e+X</value>"
        const Document = Json ? "{\"single\": \t% ,\r\n\"double\": %, \"tail\":37}" :
                         "<root>\r\n<single> \t% \r</single>\n<double>% </double><tail>37</tail></root>"
        const Cases = [
            Number{"-0", 0x8000_0000, 0x8000_0000_0000_0000},
            Number{"-0.0e+000004", 0x8000_0000, 0x8000_0000_0000_0000},
            Number{"-1.25E-1", 0xBE00_0000, 0xBFC0_0000_0000_0000},
            Number{"-1.25e-0001", 0xBE00_0000, 0xBFC0_0000_0000_0000},
            Number{"1.00000000000000011102230246251565404236316680908203126", 0x3F80_0000, 0x3FF0_0000_0000_0001},
            Number{"-65536.00390625000000000001", 0xC780_0001, 0xC0F0_0000_1000_0000}]

        var decoder: Serialization.Decoder!{S}
        var scalar = -8.25_f32
        expect decoder.start(Invalid)
        var outcome: Swag.Error
        catch decoder.readTypedContent(ref scalar, f32) into outcome
        Swag.require(outcome.value() is Errors.SyntaxError and scalar == -8.25)

        for sample in Cases
        {
            let input   = Format.toString(Document, sample.token, sample.token)
            let decoded = expect decoder.readAll!{Fields}(input.toSlice())
            defer Memory.delete(decoded)
            Swag.check(cast #bit(u32, decoded.single) == sample.bits32, sample.token)
            Swag.check(cast #bit(u64, decoded.double) == sample.bits64, sample.token)
            Swag.check(decoded.tail == 37, sample.token)
        }
    }

    checkScalarFloats!{Serialization.Read.Json}()
    checkScalarFloats!{Serialization.Read.Xml}()
}

struct RoundTripF32Fields
{
    near:     f32
    overflow: Array!{f32}
    tail:     u32
}

// A permissive array overflow still leaves the following field readable.
#test
{
    func checkRecovery!{S}(input: string)
    {
        var decoder: Serialization.Decoder!{S}
        decoder.flags = .IgnoreStructFieldError
        let decoded = expect decoder.readAll!{RoundTripF32Fields}(input)
        defer Memory.delete(decoded)
        Swag.check(cast #bit (u32, decoded.near) == 0x7F7F_FFFF, input)
        Swag.check(decoded.overflow.isEmpty() and decoded.tail == 37, input)
    }

    let json = String.join("{\"near\":3.4028235e38,\"overflow\":[1,", RoundTripF32OverflowMidpoint, "],\"tail\":37}")
    let xml  = String.join("<root><near>3.4028235e38</near><overflow>1 ",
                           RoundTripF32OverflowMidpoint,
                           "</overflow><tail>37</tail></root>")
    checkRecovery!{Serialization.Read.Json}(json)
    checkRecovery!{Serialization.Read.Xml}(xml)
}

// Both textual decoders report the first malformed sequence and can then read another document.
#test
{
    func checkUtf8Position!{S}(prefix, validDocument, message: string)
    {
        struct MalformedUtf8
        {
            bytes:  [3] u8
            length: u64
        }

        const AsciiCount = 131
        const Suffixes   = [MalformedUtf8{[0xFF, 0, 0], 1},
                            MalformedUtf8{[0xED, 0xA0, 0x80], 3},
                            MalformedUtf8{[0xF0, 0x9F, 0], 2}]
        var decoder: Serialization.Decoder!{S}
        for suffix in Suffixes
        {
            var input: Array!{u8}
            input.add(cast([..] const u8, prefix))
            for AsciiCount
            {
                input.add('a'_u8)
            }

            let invalidOffset = input.count
            input.add(suffix.bytes[until suffix.length])
            var outcome: Swag.Error
            catch decoder.start(input.toSlice()) into outcome
            let error = outcome.value()
            Swag.require(error is Errors.SyntaxError)
            Swag.require(Errors.message(error) == message)
            let position = assume cast(*const Errors.SyntaxError, error)
            Swag.check(position.seek == invalidOffset and
                       position.line == 2 and
                       position.col == invalidOffset - 1,
                       message)
        }

        var decoded: String
        expect decoder.start(validDocument)
        expect decoder.readTypedContent(ref decoded, String)
        expect decoder.end()
        Swag.require(decoded == "next")
    }

    checkUtf8Position!{Serialization.Read.Json}("\r\n{\"text\":\"", "\"next\"", "JSON document is not valid UTF-8")
    checkUtf8Position!{Serialization.Read.Xml}("\r\n<text>", "<text>next</text>", "XML document is not valid UTF-8")
}
