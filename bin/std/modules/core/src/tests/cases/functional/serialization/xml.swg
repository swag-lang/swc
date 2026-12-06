#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

struct XmlPair
{
    x: s32
    y: s32
}

struct XmlPayload
{
    id:     u32
    active: bool
    name:   String
    counts: Array!{s32}
    pair:   XmlPair
}

struct XmlTextPayload
{
    value: String
}

struct XmlFloatPayload
{
    single: f32
    double: f64
}

struct XmlPairSequencePayload
{
    pairs: Array!{XmlPair}
}

struct XmlSparsePayload
{
    leading:  u32
    first:    u32
    between:  String
    second:   s64
    trailing: u64
}

const XmlAsciiFixture    = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
const XmlSparseInput     = "<root>\n  <first>31</first>\n  <second>-47</second>\n</root>"
const XmlUnicodeDocument = "<é_2><value>x</value>\r\n</é_2>"

// XML writes fields in declaration order, escapes text, and round-trips its supported values.
#test
{
    var payload: XmlPayload
    payload.id     = 7
    payload.active = true
    payload.name   = "a <b> & \"c'\r"
    payload.counts.add([-1, 0, 4])
    payload.pair = {x: 3, y: -2}

    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.Xml}
    expect encoder.writeAll(ref output, payload)
    let xml = output.toString()
    var expected: ConcatBuffer
    expected.addBytes("<root><id>7</id><active>true</active><name>")
    expected.addBytes("a &lt;b&gt; &amp; &quot;c&apos;&#13;</name>")
    expected.addBytes("<counts>-1 0 4</counts><pair><x>3</x><y>-2</y></pair></root>")
    Swag.require(xml == expected.toString())

    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    let decoded = expect decoder.readAll!{XmlPayload}(xml.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.id == 7)
    Swag.require(decoded.active)
    Swag.require(decoded.name == payload.name)
    Swag.require(Slice.equals(decoded.counts.toSlice(), [-1, 0, 4]))
    Swag.require(decoded.pair.x == 3 and decoded.pair.y == -2)
}

// XML emits portable integer signs and keeps reading older localized signs.
#test
{
    struct Integers
    {
        small: s8
        short: s16
        word:  s32
        wide:  s64
        limit: u64
    }

    let culture  = Globalization.currentCulture()
    let previous = culture.numberFormat
    defer culture.numberFormat = previous
    culture.numberFormat.negativeSign = '~'
    culture.numberFormat.positiveSign = '^'

    let payload = Integers{small: Swag.S8.Min, short: Swag.S16.Min, word: 93, wide: Swag.S64.Min, limit: Swag.U64.Max}
    const Canonical = "<root><small>-128</small><short>-32768</short><word>93</word><wide>-9223372036854775808</wide><limit>18446744073709551615</limit></root>"
    const Legacy    = "<root><small>~128</small><short>~32768</short><word>^93</word><wide>~9223372036854775808</wide><limit>18446744073709551615</limit></root>"
    const AsciiPlus = "<root><small>-128</small><short>-32768</short><word>+93</word><wide>-9223372036854775808</wide><limit>18446744073709551615</limit></root>"
    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.Xml}
    expect encoder.writeAll(ref output, payload)
    Swag.require(output.toString() == Canonical)

    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    for input in [Canonical, Legacy, AsciiPlus]
    {
        let decoded = expect decoder.readAll!{Integers}(input)
        defer Memory.delete(decoded)
        Swag.require(decoded.small == payload.small and
                     decoded.short == payload.short and
                     decoded.word == payload.word)
        Swag.require(decoded.wide == payload.wide and decoded.limit == payload.limit)
    }

    xmlAssertNative(" ~42<", -42_s64)
    xmlAssertNative(" ^17<", 17_s64)
}

// Wide integer arrays keep their exact decimal bytes across staging and output boundaries.
#test
{
    const Repetitions  = 32_u64
    const SignedValues = [Swag.S64.Min, 0_s64, Swag.S64.Max, -10_s64]
    const FixedValues  = [Swag.U64.Max, 0_u64, 9223372036854775808_u64, 7_u64]
    const SignedTokens = "-9223372036854775808 0 9223372036854775807 -10"
    const FixedTokens  = "18446744073709551615 0 9223372036854775808 7"
    #assert(SignedTokens.count * Repetitions > 1024 and FixedTokens.count * Repetitions > 1024)

    struct IntegerArrays
    {
        values: Array!{s64}
        fixed:  [Repetitions * FixedValues.count] u64
        tail:   u32
    }

    func appendTokenGroups(output: *String, tokens: string, count: u64)
    {
        for index in count
        {
            if index
            {
                output.append(" ")
            }

            output.append(tokens)
        }
    }

    var payload: IntegerArrays
    for Repetitions
    {
        payload.values.add(SignedValues)
    }

    for ref value, index in payload.fixed
    {
        deref value = FixedValues[index % FixedValues.count]
    }

    payload.tail = 71

    var expected: String = "<root><values>"
    appendTokenGroups(ref expected, SignedTokens, Repetitions)
    expected.append("</values><fixed>")
    appendTokenGroups(ref expected, FixedTokens, Repetitions)
    expected.append("</fixed><tail>71</tail></root>")

    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.Xml}
    output.setBucketSize(11)
    expect encoder.writeAll(ref output, payload)
    let wire = output.toString()
    Swag.require(wire == expected)

    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    let decoded = expect decoder.readAll!{IntegerArrays}(wire.toSlice())
    defer Memory.delete(decoded)
    Swag.require(Slice.equals(decoded.values.toSlice(), payload.values.toSlice()))
    Swag.require(Slice.equals(decoded.fixed, payload.fixed) and decoded.tail == 71)
}

// Nested numeric and Boolean rows share separators without adding spaces inside struct elements.
#test
{
    struct NestedArrays
    {
        matrix:  [2][2] u16
        samples: [2][2][2] f32
        flags:   [2][2] bool
        pairs:   [2] XmlPair
        tail:    u32
    }

    var payload: NestedArrays
    payload.matrix  = [[0_u16, 64541], [54565, 1]]
    payload.samples = [[[1.25_f32, -2.5], [3.75, 4.5]], [[5.125, 6.25], [-7.5, 8]]]
    payload.flags   = [[true, false], [false, true]]
    payload.pairs   = [XmlPair{x: 3, y: -2}, XmlPair{x: 11, y: 7}]
    payload.tail    = 37

    const StructTail = "<pairs><x>3</x><y>-2</y><x>11</x><y>7</y></pairs><tail>37</tail></root>"
    let expected = String.join("<root><matrix>0 64541 54565 1</matrix>",
                               "<samples>1.25 -2.5 3.75 4.5 5.125 6.25 -7.5 8</samples>",
                               "<flags>true false false true</flags>",
                               StructTail)
    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.Xml}
    output.setBucketSize(11)
    expect encoder.writeAll(ref output, payload)
    let wire = output.toString()
    Swag.require(wire.endsWith(StructTail), wire)
    let matches = wire == expected
    Swag.check(matches, wire)
    if not matches
    {
        return
    }

    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    let decoded = expect decoder.readAll!{NestedArrays}(wire.toSlice())
    defer Memory.delete(decoded)
    for index in 2
    {
        Swag.require(Slice.equals(decoded.matrix[index], payload.matrix[index]))
        Swag.require(Slice.equals(decoded.flags[index], payload.flags[index]))
        Swag.require(decoded.pairs[index].x == payload.pairs[index].x and decoded.pairs[index].y == payload.pairs[index].y)
        for row in 2
        {
            Swag.require(Slice.equals(decoded.samples[index][row], payload.samples[index][row]))
        }
    }

    Swag.require(decoded.tail == payload.tail)
}

// XML writes floating-point values with an invariant decimal separator.
#test
{
    let payload = XmlFloatPayload{single: 1.5, double: -2.25}

    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.Xml}
    expect encoder.writeAll(ref output, payload)
    let xml = output.toString()
    Swag.require(xml == "<root><single>1.5</single><double>-2.25</double></root>")

    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    let decoded = expect decoder.readAll!{XmlFloatPayload}(xml.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.single == payload.single and decoded.double == payload.double)
}

// XML reads the nonfinite tokens written for both floating-point widths.
#test
{
    struct NonfiniteValues
    {
        singles: [3] f32
        doubles: [3] f64
        tail:    u32
    }

    var payload: NonfiniteValues
    payload.singles = [Swag.F32.Inf, Swag.F32.NegInf, cast #bit (f32, 0x7FC0_0001_u32)]
    payload.doubles = [Swag.F64.NaN, Swag.F64.Inf, Swag.F64.NegInf]
    payload.tail    = 41

    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.Xml}
    expect encoder.writeAll(ref output, payload)
    let wire = output.toString()
    Swag.require(wire == "<root><singles>+Inf -Inf NaN</singles><doubles>NaN +Inf -Inf</doubles><tail>41</tail></root>")

    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    let decoded = expect decoder.readAll!{NonfiniteValues}(wire.toSlice())
    defer Memory.delete(decoded)
    Swag.require(cast #bit (u32, decoded.singles[0]) == 0x7F80_0000_u32)
    Swag.require(cast #bit (u32, decoded.singles[1]) == 0xFF80_0000_u32)
    let singleNaN = cast #bit (u32, decoded.singles[2])
    Swag.require((singleNaN & 0x7FFF_FFFF_u32) > 0x7F80_0000_u32)

    let doubleNaN = cast #bit (u64, decoded.doubles[0])
    Swag.require((doubleNaN & 0x7FFF_FFFF_FFFF_FFFF_u64) > 0x7FF0_0000_0000_0000_u64)
    Swag.require(cast #bit (u64, decoded.doubles[1]) == 0x7FF0_0000_0000_0000_u64)
    Swag.require(cast #bit (u64, decoded.doubles[2]) == 0xFFF0_0000_0000_0000_u64)
    Swag.require(decoded.tail == payload.tail)
}

// Repeated ASCII runs preserve the exact wire form around escape and UTF-8 boundaries.
#test
{
    const Escapes  = ["&", "<", ">", "\"", "'", "\r"]
    const Entities = ["&amp;", "&lt;", "&gt;", "&quot;", "&apos;", "&#13;"]
    const Utf8Tail = "\t\n\u00E9\u20AC\uFFFD\U0001F642\U0001FFFE"
    for boundary in [15_u64, 16, 17, 31, 32, 33]
    {
        var payload:  XmlTextPayload
        var expected: String = "<root><value>"
        for marker, index in Escapes
        {
            let count = index == 0 ? boundary : boundary + 16
            let span  = XmlAsciiFixture[index until index + count]
            payload.value.append(span)
            payload.value.append(marker)
            expected.append(span)
            expected.append(Entities[index])
        }

        payload.value.append(Utf8Tail)
        payload.value.append(XmlAsciiFixture)
        expected.append(Utf8Tail)
        expected.append(XmlAsciiFixture)
        expected.append("</value></root>")

        var output:  ConcatBuffer
        var encoder: Serialization.Encoder!{Serialization.Write.Xml}
        expect encoder.writeAll(ref output, payload)
        let wire = output.toString()
        Swag.require(Slice.equals(wire.toSlice(), expected.toSlice()))

        var decoder: Serialization.Decoder!{Serialization.Read.Xml}
        let decoded = expect decoder.readAll!{XmlTextPayload}(wire.toSlice())
        defer Memory.delete(decoded)
        Swag.require(decoded.value == payload.value)

        // A raw carriage return is legal and normalizes to LF. Its entity keeps the CR.
        var raw = String.from(expected)
        raw.replace("&#13;", "\r")
        var normalizedValue = String.from(payload.value)
        normalizedValue.replace('\r', "\n")
        let normalized = expect decoder.readAll!{XmlTextPayload}(raw.toSlice())
        defer Memory.delete(normalized)
        Swag.require(normalized.value == normalizedValue)
    }
}

// XML 1.0 forbids these raw characters in full blocks and at the end of the input.
#test
{
    const Invalid = ["\x00", "\x01", "\x1F", "\uFFFE", "\uFFFF"]
    for offset in [15_u64, 16, 17, 31, 32, 33]
    {
        for character in Invalid
        {
            for suffix in ["", XmlAsciiFixture]
            {
                let value = String.join(XmlAsciiFixture[until offset], character, suffix)
                var reader:    Serialization.Read.Xml
                var readError: Swag.Error
                catch reader.startRead(value.toSlice()) into readError
                Swag.require(readError.value() is SyntaxError)
                let syntax = assume cast(*const SyntaxError, readError.value())
                Swag.require(syntax.seek == offset)

                let payload = XmlTextPayload{value: value}
                var output:     ConcatBuffer
                var encoder:    Serialization.Encoder!{Serialization.Write.Xml}
                var writeError: Swag.Error
                discard catch encoder.writeAll(ref output, payload) into writeError
                Swag.require(writeError.value() is Errors.SerializationError)
            }
        }
    }
}

// XML 1.0-forbidden text fails instead of producing a document the reader rejects.
#test
{
    let value = XmlTextPayload{value: "before\x01after"}
    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.Xml}
    var error:   Swag.Error
    discard catch encoder.writeAll(ref output, value) into error
    Swag.require(error.value() is Errors.SerializationError)
}

// XML output rejects invalid UTF-8 bytes instead of emitting an invalid document.
#test
{
    const InvalidUtf8: [1] u8 = [0xFF]
    let value = XmlTextPayload{value: Swag.makeString(ref InvalidUtf8[0], InvalidUtf8.count)}

    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.Xml}
    var error:   Swag.Error
    discard catch encoder.writeAll(ref output, value) into error
    Swag.require(error.value() is Errors.SerializationError)
}

// XML string content keeps leading and trailing whitespace.
#test
{
    let xml = "<payload><value>  preserve this  </value></payload>"

    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    let decoded = expect decoder.readAll!{XmlTextPayload}(cast([..] const u8, xml))
    defer Memory.delete(decoded)
    Swag.require(decoded.value == "  preserve this  ")
}

// A native array replaces its destination only after its values and closing tag are valid.
#test
{
    const Original: [3] u16 = [42, 43, 44]
    const Invalid = ["<values>1 2 bad</values>", "<values>1 2", "<values>1 2</other>"]
    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    var values:  Array!{u16}
    values.add(Original)

    for input in Invalid
    {
        expect decoder.start(input)
        var outcome: Swag.Error
        catch decoder.readTypedContent(ref values, #typeof(values)) into outcome
        Swag.require(outcome.value() is Errors.SyntaxError, input)
        Swag.require(Slice.equals(values.toSlice(), Original), input)
    }

    expect decoder.start("<values>\t3\r\n65535 </values>")
    expect decoder.readTypedContent(ref values, #typeof(values))
    expect decoder.end()
    Swag.require(Slice.equals(values.toSlice(), [3_u16, 65535]))

    struct Record
    {
        values: Array!{u16}
        flags:  Array!{bool}
        tail:   u32
    }

    // A permissive field error must leave the following field readable.
    decoder.flags = .IgnoreStructFieldError
    let record = expect decoder.readAll!{Record}("<r><values>1 65536 2</values><tail>37</tail></r>")
    defer Memory.delete(record)
    Swag.require(record.values.isEmpty() and record.tail == 37)

    const Prefix = "<r><values>7</values><flags>\r\n"
    var tokens:   String
    var expected: Array!{bool}
    for 64
    {
        tokens.append("true\tfalse\r\nTrue\tFALSE 1\r0 ")
        expected.add([true, false, true, false, true, false])
    }

    expected.add(true)
    let good = String.join(Prefix, tokens, "true</flags><tail>97</tail></r>")
    for invalid in ["yes", "no", "truefalse"]
    {
        decoder.flags = .None
        expect decoder.start(good.toSlice())
        expect decoder.readTypedContent(record, Record)
        expect decoder.end()
        Swag.require(Slice.equals(record.flags.toSlice(), expected.toSlice()) and record.tail == 97)

        let input = String.join(Prefix, tokens, invalid, "</flags><tail>113</tail></r>")
        expect decoder.start(input.toSlice())
        var outcome: Swag.Error
        catch decoder.readTypedContent(record, Record) into outcome
        Swag.require(outcome.value() is Errors.SyntaxError, invalid)
        Swag.require(Slice.equals(record.flags.toSlice(), expected.toSlice()) and record.tail == 97)

        decoder.flags = .IgnoreStructFieldError
        expect decoder.start(input.toSlice())
        expect decoder.readTypedContent(record, Record)
        expect decoder.end()
        Swag.require(record.flags.isEmpty() and record.tail == 113)
    }
}

func checkXmlFixedReadFailure!{T}(input: string, original: T)
{
    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    var values = original
    expect decoder.start(input)
    var outcome: Swag.Error
    catch decoder.readTypedContent(ref values, T) into outcome
    Swag.check(outcome.value() is Errors.SyntaxError, input)
    Swag.check(Slice.equals(values, original), input)
}

// A failed fixed-size read retains every entry, including ones before the error.
#test
{
    const Original: [3] u16 = [42, 43, 44]
    const Invalid = ["<values>1 bad 3</values>", "<values>1 65536 3</values>",
                     "<values>1 2</values>", "<values>1"]
    for input in Invalid
    {
        checkXmlFixedReadFailure(input, Original)
    }

    checkXmlFixedReadFailure("<values>1 256 3</values>", [42_u8, 43, 44])
    checkXmlFixedReadFailure("<values>1.25 1e309 -2.5</values>", [42.25_f64, 43.5, 44.75])
    checkXmlFixedReadFailure("<values>TRUE maybe false</values>", [false, true, true])

    // The final token changes without changing the array shape or input size.
    let prefix = String.join("<values>1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 ",
                             "17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 ")
    let invalid = String.join(prefix, "65536</values>")
    let valid   = String.join(prefix, "60000</values>")
    var original: [33] u16
    for index in original.count
    {
        original[index] = cast(u16, 200 + index)
    }

    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    var values = original
    expect decoder.start(invalid.toSlice())
    var outcome: Swag.Error
    catch decoder.readTypedContent(ref values, #typeof(values)) into outcome
    Swag.check(outcome.value() is Errors.SyntaxError, invalid)
    Swag.check(Slice.equals(values, original), invalid)

    expect decoder.start(valid.toSlice())
    expect decoder.readTypedContent(ref values, #typeof(values))
    expect decoder.end()
    for index in values.count - 1
    {
        Swag.require(values[index] == index + 1)
    }

    Swag.require(values[values.count - 1] == 60_000)
}

// Permissive reading resets a failed fixed-size field and resumes at its sibling.
#test
{
    struct Record
    {
        values: [3] u16
        flags:  [3] bool
        tail:   u32
    }

    const Input = "<root><values>1 65536 3</values><flags>TRUE maybe false</flags><tail>37</tail></root>"
    var record = Record{values: [42_u16, 43, 44], flags: [true, true, true], tail: 97}
    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    decoder.flags = .IgnoreStructFieldError
    expect decoder.start(Input)
    expect decoder.readTypedContent(ref record, Record)
    expect decoder.end()
    Swag.require(Slice.equals(record.values, [0_u16, 0, 0]))
    Swag.require(Slice.equals(record.flags, [false, false, false]))
    Swag.require(record.tail == 37)
}

// Fixed-size readers consume their requested prefix of the flat XML sequence.
#test
{
    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    var matrix:  [2][3] u16
    expect decoder.start("<matrix>\t11 0x16 33\n44 55 66</matrix>")
    expect decoder.readTypedContent(ref matrix, #typeof(matrix))
    expect decoder.end()
    Swag.require(Slice.equals(matrix[0], [11_u16, 22, 33]))
    Swag.require(Slice.equals(matrix[1], [44_u16, 55, 66]))

    var flags: [3] bool
    expect decoder.start("<flags>TRUE 0 False</flags>")
    expect decoder.readTypedContent(ref flags, #typeof(flags))
    expect decoder.end()
    Swag.require(Slice.equals(flags, [true, false, false]))

    var values: [3] u16
    expect decoder.start("<values>1 2 3 4</values>")
    expect decoder.readTypedContent(ref values, #typeof(values))
    Swag.require(Slice.equals(values, [1_u16, 2, 3]))
    var outcome: Swag.Error
    catch decoder.end() into outcome
    Swag.require(outcome.value() is Errors.SyntaxError)

    let reader: Serialization.IDecoder = ref decoder
    expect reader.start("<bytes>0 127 255 32</bytes>")
    let raw = unwrap (expect reader.readBufferU8(3))
    defer Memory.free(raw, 3)
    Swag.require(Slice.equals(Swag.makeSlice(cast([*] u8, raw), 3), [0_u8, 127, 255]))
    Swag.require(expect reader.readU8() == 32)
    expect reader.end()
}

// A decimal prefix and historically accepted tokens share the same sequence.
#test
{
    struct MixedIntegers
    {
        signed:   Array!{s64}
        unsigned: Array!{u64}
        tail:     u32
    }

    const Input    = "<root><signed> \t-12\t-0\n19\r-13 +7\r\n0008\t91 </signed><unsigned>\n0\t42\r18446744073709551615 0xff\r\n0b11\t19 </unsigned><tail>71</tail></root>"
    const Signed   = [-12_s64, 0, 19, -13, 7, 8, 91]
    const Unsigned = [0_u64, 42, Swag.U64.Max, 255, 3, 19]
    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    let decoded = expect decoder.readAll!{MixedIntegers}(Input)
    defer Memory.delete(decoded)
    Swag.require(Slice.equals(decoded.signed.toSlice(), Signed))
    Swag.require(Slice.equals(decoded.unsigned.toSlice(), Unsigned))
    Swag.require(decoded.tail == 71)
}

// Float sequences can resume canonical decimals after historically accepted spellings.
#test
{
    struct MixedFloats
    {
        singles: Array!{f32}
        doubles: Array!{f64}
        tail:    u32
    }

    const Singles = " \t1.5\t-0\n2.25\r+3.5\r\n4.25e+1\tNaN\r.5\t1.0000000596046447 1.0000000596046448 "
    const Doubles = "\n0.125\t-0.0\r1.25e2\r\n+2.5 0.75\t+Inf\r0003.125\t-8.75E-1 19.25 "
    let input   = Format.toString("<root><singles>%</singles><doubles>%</doubles><tail>71</tail></root>", Singles, Doubles)
    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    let decoded = expect decoder.readAll!{MixedFloats}(input.toSlice())
    defer Memory.delete(decoded)

    let singles = decoded.singles.toSlice()
    Swag.require(singles.count == 9)
    Swag.require(Slice.equals(singles[until 5], [1.5_f32, 0, 2.25, 3.5, 42.5]))
    Swag.require(cast #bit(u32, singles[1]) == 0x8000_0000_u32)
    let singleNaN = cast #bit(u32, singles[5])
    Swag.require((singleNaN & 0x7FFF_FFFF_u32) > 0x7F80_0000_u32)
    Swag.require(singles[6] == 0.5)
    Swag.require(cast #bit(u32, singles[7]) == 0x3F80_0000_u32)
    Swag.require(cast #bit(u32, singles[8]) == 0x3F80_0001_u32)

    let doubles = decoded.doubles.toSlice()
    Swag.require(doubles.count == 9)
    Swag.require(Slice.equals(doubles[until 5], [0.125_f64, 0, 125, 2.5, 0.75]))
    Swag.require(cast #bit(u64, doubles[1]) == 0x8000_0000_0000_0000_u64)
    Swag.require(cast #bit(u64, doubles[5]) == 0x7FF0_0000_0000_0000_u64)
    Swag.require(Slice.equals(doubles[6 to], [3.125_f64, -0.875, 19.25]))
    Swag.require(decoded.tail == 71)
}

// Unsupported dynamic sequences fail explicitly instead of returning incomplete XML.
#test
{
    var value: XmlPairSequencePayload
    value.pairs.add({x: 1, y: 2})

    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.Xml}
    var error:   Swag.Error
    discard catch encoder.writeAll(ref output, value) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}

// Missing fields in a permissive direct read keep their destination values.
#test
{
    var payload = XmlSparsePayload{leading: 13, first: 17, between: "retained", second: -23, trailing: 29}
    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    decoder.flags = .IgnoreStructFieldError
    expect decoder.start(XmlSparseInput)
    expect decoder.readTypedContent(ref payload, XmlSparsePayload)
    expect decoder.end()
    Swag.require(payload.leading == 13 and payload.between == "retained" and payload.trailing == 29)
    Swag.require(payload.first == 31 and payload.second == -47)

    const UnknownElement = "<root><first>31</first><second>-47</second><unexpected>89</unexpected></root>"
    var outcome: Swag.Error
    catch CoreTests.readAndDelete!{XmlSparsePayload, Serialization.Read.Xml}(ref decoder, UnknownElement) into outcome
    Swag.require(outcome.value() is Errors.SyntaxError)
}

// The same missing fields fail in strict mode.
#test
{
    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    var outcome: Swag.Error
    catch CoreTests.readAndDelete!{XmlSparsePayload, Serialization.Read.Xml}(ref decoder, XmlSparseInput) into outcome
    Swag.require(outcome.value() is Errors.SyntaxError)
}

// Direct reads decode escaped enum text and recover from an unknown value in permissive mode.
#test
{
    enum Label: string
    {
        Ready   = "ready"
        Checked = "done <&>"
    }

    enum OptionalLabel: maybe string
    {
        Absent = null
        Ready  = "ready"
    }

    struct Record
    {
        label:    Label         = .Ready
        optional: OptionalLabel = .Ready
        tail:     u32
    }

    const Valid   = "<r><label>done &lt;&amp;&gt;</label><optional>ready</optional><tail>37</tail></r>"
    const Unknown = "<r><label>unknown &amp; unchecked</label><optional>unknown</optional><tail>73</tail></r>"
    var payload: Record
    var decoder: Serialization.Decoder!{Serialization.Read.Xml}

    expect decoder.start(Valid)
    expect decoder.readTypedContent(ref payload, Record)
    expect decoder.end()
    Swag.require(payload.label == .Checked and payload.tail == 37)

    expect decoder.start(Unknown)
    var outcome: Swag.Error
    catch decoder.readTypedContent(ref payload, Record) into outcome
    let error = outcome.value()
    Swag.require(error is Errors.SerializationError)
    Swag.require(Errors.message(error) == "serialized value is not a member of the requested enum")
    Swag.require(payload.label == .Checked and payload.tail == 37)

    decoder.flags = .IgnoreStructFieldError
    expect decoder.start(Unknown)
    expect decoder.readTypedContent(ref payload, Record)
    expect decoder.end()
    Swag.require(payload.label == .Checked and payload.optional == .Absent and payload.tail == 73)

    // The value was assigned before the unexpected child made the field fail.
    expect decoder.start("<r><label>ready<extra>x</extra></label><optional>ready</optional><tail>83</tail></r>")
    expect decoder.readTypedContent(ref payload, Record)
    expect decoder.end()
    Swag.require(payload.label == .Checked and payload.optional == .Ready and payload.tail == 83)

    var missing: Record
    expect decoder.start("<r><tail>91</tail></r>")
    expect decoder.readTypedContent(ref missing, Record)
    expect decoder.end()
    Swag.require(missing.label == .Ready and missing.optional == .Ready and missing.tail == 91)
}

// Permissive mode reports the original error when it cannot recover a required field.
#test
{
    struct BorrowedRecord
    {
        text: string
        tail: u32
    }

    var payload = BorrowedRecord{text: "retained", tail: 97}
    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    decoder.flags = .IgnoreStructFieldError
    expect decoder.start("<r><text>new &amp; text</text><tail>73</tail></r>")
    var outcome: Swag.Error
    catch decoder.readTypedContent(ref payload, BorrowedRecord) into outcome
    let error = outcome.value()
    Swag.require(error is Errors.SerializationError)
    Swag.require(Errors.message(error) == "deserializing a borrowed string is unsupported")
    Swag.require(payload.text == "retained" and payload.tail == 97)
}

// Permissive recovery discards malformed field payloads with matching tags.
#test
{
    struct Record
    {
        number: s32
        text:   String
        tail:   u32
    }

    const Input = "<root><number>7rest<inner>discard</inner></number><text>left&unknown;right</text><tail>37</tail></root>"
    var payload = Record{number: 42, text: "retained", tail: 97}
    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    decoder.flags = .IgnoreStructFieldError
    expect decoder.start(Input)
    expect decoder.readTypedContent(ref payload, Record)
    expect decoder.end()
    Swag.require(payload.number == 0)
    Swag.require(payload.text.isEmpty())
    Swag.require(payload.tail == 37)

    const Unbalanced = "<root><number>7rest<inner>discard</other></number><text>valid</text><tail>37</tail></root>"
    var outcome: Swag.Error
    catch CoreTests.readAndDelete!{Record, Serialization.Read.Xml}(ref decoder, Unbalanced) into outcome
    Swag.require(outcome.value() is Errors.SyntaxError)
}

// Fields are elements in declaration order, a sequence holds blank-separated values, and text
// decodes predefined entities and XML character references.
#test
{
    let source: String = "\uFEFF<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<payload>\n  <id>7</id>\n  <active>true</active>\n  <name>a &lt;b&gt; &amp; &quot;c&apos;</name>\n  <counts> -1 0 4 </counts>\n  <pair><x>3</x><y>-2</y></pair>\n</payload>\n"

    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    let decoded = expect decoder.readAll!{XmlPayload}(source.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.id == 7)
    Swag.require(decoded.active)
    Swag.require(decoded.name == "a <b> & \"c'")
    Swag.require(Slice.equals(decoded.counts.toSlice(), [-1, 0, 4]))
    Swag.require(decoded.pair.x == 3 and decoded.pair.y == -2)
}

// A reordered element, a mismatched end tag, an unknown entity, and a bad value all fail.
#test
{
    const InvalidXml = [
        "<p><active>true</active><id>7</id><name></name><counts></counts><pair><x>0</x><y>0</y></pair></p>",
        "<p><id>7</id><active>true</active><name>n</nom><counts></counts><pair><x>0</x><y>0</y></pair></p>",
        "<p><id>7</id><active>true</active><name>&nbsp;</name><counts></counts><pair><x>0</x><y>0</y></pair></p>",
        "<p><id>-7</id><active>true</active><name></name><counts></counts><pair><x>0</x><y>0</y></pair></p>",
        "<p><id>7</id><active>true</active><name></name><counts></counts><pair><x>0</x><y>0</y></pair></p> trailing"]

    for input in InvalidXml
    {
        var decoder:    Serialization.Decoder!{Serialization.Read.Xml}
        var errOutcome: Swag.Error
        catch CoreTests.readAndDelete!{XmlPayload, Serialization.Read.Xml}(ref decoder, cast([..] const u8, input)) into errOutcome
        let err = errOutcome.value()
        Swag.require(err != null)
    }
}

// XML whitespace is exactly space, tab, line feed and carriage return; Latin-1 NEL and
// non-breaking space cannot stand in for it outside text.
#test
{
    const InvalidXml = [
        "\u00A0<payload><value>x</value></payload>",
        "<p><id>7</id><active>true</active><name></name><counts>1\u00A02</counts><pair><x>0</x><y>0</y></pair></p>",
        "<p><id>7</id><active>true</active><name></name><counts>1\u00852</counts><pair><x>0</x><y>0</y></pair></p>"]

    for input in InvalidXml
    {
        var decoder:      Serialization.Decoder!{Serialization.Read.Xml}
        var errorOutcome: Swag.Error
        catch CoreTests.readAndDelete!{XmlPayload, Serialization.Read.Xml}(ref decoder, cast([..] const u8, input)) into errorOutcome
        Swag.require(errorOutcome.value() is Errors.SyntaxError)
    }
}

#test
{
    let invalidXml: String = "<p>\n<id>7</id>\n<active>true</active>\n<name>x\ny&amq;</name><counts></counts><pair><x>0</x><y>0</y></pair></p>"
    var decoder:    Serialization.Decoder!{Serialization.Read.Xml}
    var errOutcome: Swag.Error
    discard catch CoreTests.readAndDelete!{XmlPayload, Serialization.Read.Xml}(ref decoder, invalidXml.toSlice()) into errOutcome
    let syntax = expect cast(*SyntaxError, errOutcome.value())
    Swag.require(Errors.message(errOutcome.value()) == "unknown XML entity")
    Swag.require(syntax.seek == 47 and syntax.line == 5 and syntax.col == 3)
}

// The root reader rejects a malformed XML declaration and tags without either delimiter.
#test
{
    struct MalformedDocument
    {
        input:   string
        message: string
        seek:    u64
        line:    u64
        column:  u64
    }

    const MissingOpening = "malformed tag, missing opening [[<]]"
    let malformedDocuments = [
        MalformedDocument{"<?xml version=\"1.0\"<p>", "malformed XML declaration, missing closing [[?>]]", 0, 1, 1},
        MalformedDocument{" \r\n\tp>", MissingOpening, 5, 2, 3},
        MalformedDocument{"\r\n", MissingOpening, 2, 2, 1},
        // The last '>' belongs to the backing string but lies outside this input.
        MalformedDocument{XmlUnicodeDocument[until XmlUnicodeDocument.count - 1], "malformed tag, missing closing [[>]]", 30, 2, 7}]

    for malformed in malformedDocuments
    {
        var decoder:      Serialization.Decoder!{Serialization.Read.Xml}
        var errorOutcome: Swag.Error
        catch CoreTests.readAndDelete!{XmlTextPayload, Serialization.Read.Xml}(ref decoder, malformed.input) into errorOutcome
        let error = errorOutcome.value()
        Swag.require(error is SyntaxError, malformed.input)
        Swag.require(Errors.message(error) == malformed.message, malformed.input)
        let syntax = assume cast(*const SyntaxError, error)
        Swag.require(syntax.seek == malformed.seek and
                     syntax.line == malformed.line and
                     syntax.col == malformed.column,
                     malformed.input)
    }
}

// Document roots may be arbitrary XML Names, but tags cannot contain invalid names or whitespace.
#test
{
    const InvalidRoots = [
        "<1><value>x</value></1>",
        "< p ><value>x</value></ p >",
        "<p\u00A0q><value>x</value></p\u00A0q>"]

    for input in InvalidRoots
    {
        var decoder:    Serialization.Decoder!{Serialization.Read.Xml}
        var errOutcome: Swag.Error
        catch CoreTests.readAndDelete!{XmlTextPayload, Serialization.Read.Xml}(ref decoder, cast([..] const u8, input)) into errOutcome
        Swag.require(errOutcome.value() is SyntaxError)
    }

    const ValidRoots = [XmlUnicodeDocument, "<frà><value>x</value></frà>"]
    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    for input in ValidRoots
    {
        let decoded = expect decoder.readAll!{XmlTextPayload}(input)
        defer Memory.delete(decoded)
        Swag.require(decoded.value == "x")
    }
}

// Direct XML field names follow the same grammar as names parsed by the reader.
#test
{
    func writeNumber(writer: Serialization.IEncoder, field: TypeValue)
    {
        expect writer.beginField(field)
        writer.writeU32(37)
        expect writer.endField(field)
    }

    struct InvalidName
    {
        name:  maybe string
        label: string
    }

    const UnknownByte: [2] u8 = ['x', 0xFF]
    const Truncated:   [2] u8 = [0xE2, 0x82]
    let invalid = [InvalidName{null, "missing name"},
                   InvalidName{"", "empty name"},
                   InvalidName{"1field", "leading digit"},
                   InvalidName{"a?b", "punctuation in name"},
                   InvalidName{"\u00B7x", "middle dot used as a leading character"},
                   InvalidName{Swag.makeString(UnknownByte.buffer, UnknownByte.count), "invalid UTF-8 byte in name"},
                   InvalidName{Swag.makeString(Truncated.buffer, Truncated.count), "truncated UTF-8 in name"}]

    var output:  ConcatBuffer
    var encoder: Serialization.Encoder!{Serialization.Write.Xml}
    let writer:  Serialization.IEncoder = ref encoder
    for item in invalid
    {
        output.clear()
        expect writer.start(ref output)
        writeNumber(writer, TypeValue{name: item.name, pointedType: #typeof(u32)})
        var outcome: Swag.Error
        catch writer.end() into outcome
        let error = outcome.value()
        Swag.check(error is Errors.SerializationError and
                   Errors.message(error) == "XML output contains an invalid element name",
                   item.label)
    }

    var decoder: Serialization.Decoder!{Serialization.Read.Xml}
    let reader:  Serialization.IDecoder = ref decoder
    const Names = ["\u00E9\u0301_2", "\uFFFD\u00B7x", "\U00010400",
                   "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghi",
                   "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghij"]
    for name in Names
    {
        let field = TypeValue{name: name, pointedType: #typeof(u32)}
        output.clear()
        expect writer.start(ref output)
        writeNumber(writer, field)
        expect writer.end()
        let wire     = output.toString()
        let expected = String.join("<root><", name, ">37</", name, "></root>")
        Swag.require(wire == expected, wire)

        expect reader.start(wire.toSlice())
        Swag.require(expect reader.beginField(field))
        let number = expect reader.readU32()
        Swag.require(number == 37)
        expect reader.endField(field)
        expect reader.end()
    }
}

// XML input is rejected at the boundary when its bytes are not valid UTF-8.
#test
{
    let invalidXml:   [4] u8 = ['<'_u8, 'p', '>', 0xFF]
    var decoder:      Serialization.Read.Xml
    var errorOutcome: Swag.Error
    catch decoder.startRead(invalidXml) into errorOutcome
    Swag.require(errorOutcome.value() is SyntaxError)
}

#test
{
    let numericEntities: String = "<p><value>&#233;&#x1F600;</value></p>"
    var decoder:         Serialization.Decoder!{Serialization.Read.Xml}
    let decoded = expect decoder.readAll!{XmlTextPayload}(numericEntities.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.value == "é😀")

    struct InvalidReference
    {
        text:    string
        message: string
        offset:  u64
    }

    const Empty             = "empty XML character reference"
    const Forbidden         = "XML character reference names a character forbidden by XML 1.0"
    const Overflow          = "XML character reference is outside the Unicode range"
    const Malformed         = "malformed XML character reference"
    const Prefix            = "<p>\r\n<value>"
    const InvalidReferences = [
        InvalidReference{"&#;", Empty, 2},
        InvalidReference{"&#x;", Empty, 3},
        InvalidReference{"&#0;", Forbidden, 4},
        InvalidReference{"&#1;", Forbidden, 4},
        InvalidReference{"&#xD800;", Forbidden, 8},
        InvalidReference{"&#xDFFF;", Forbidden, 8},
        InvalidReference{"&#x110000;", Overflow, 8},
        InvalidReference{"&#999999999999999999999999;", Overflow, 8},
        InvalidReference{"&#x1G;", Malformed, 4},
        InvalidReference{"&#233</value></p>", Malformed, 5},
        InvalidReference{"&#233", Malformed, 5}]

    for reference in InvalidReferences
    {
        var invalidXml: String = Prefix
        invalidXml.append(reference.text)
        var errorOutcome: Swag.Error
        catch CoreTests.readAndDelete!{XmlTextPayload, Serialization.Read.Xml}(ref decoder, cast([..] const u8, invalidXml)) into errorOutcome
        let error = errorOutcome.value()
        Swag.require(error is SyntaxError, reference.text)
        Swag.require(Errors.message(error) == reference.message, reference.text)
        let syntax = assume cast(*const SyntaxError, error)
        Swag.require(syntax.seek == Prefix.count + reference.offset and
                     syntax.line == 2 and
                     syntax.col == 8 + reference.offset,
                     reference.text)
    }
}

// XML 1.0 rejects forbidden controls but permits tab, line feed, and carriage return in text.
#test
{
    let invalidXml:   String = "<p><value>before\x01after</value></p>"
    var decoder:      Serialization.Decoder!{Serialization.Read.Xml}
    var errorOutcome: Swag.Error
    catch CoreTests.readAndDelete!{XmlTextPayload, Serialization.Read.Xml}(ref decoder, invalidXml.toSlice()) into errorOutcome
    Swag.require(errorOutcome.value() is SyntaxError)

    let validXml: String = "<p><value>a\tb\nc\rd</value></p>"
    let decoded = expect decoder.readAll!{XmlTextPayload}(validXml.toSlice())
    defer Memory.delete(decoded)
    Swag.require(decoded.value.count == 7)

    let lineEndXml: String = "<p><value>&lt;\r\n&gt;\r&amp;&quot;&apos;&#xD;</value></p>"
    let normalized         = expect decoder.readAll!{XmlTextPayload}(lineEndXml.toSlice())
    defer Memory.delete(normalized)
    Swag.require(normalized.value == "<\n>\n&\"'\r")
}

// XML character data cannot contain the reserved `]]>` terminator.
#test
{
    let invalidXml:   String = "<p><value>before]]>after</value></p>"
    var decoder:      Serialization.Decoder!{Serialization.Read.Xml}
    var errorOutcome: Swag.Error
    catch CoreTests.readAndDelete!{XmlTextPayload, Serialization.Read.Xml}(ref decoder, invalidXml.toSlice()) into errorOutcome
    Swag.require(errorOutcome.value() is Errors.SyntaxError)
}

// Numeric dispatch keeps the value width and leaves the following tag unread.
func xmlAssertNative!{T}(input: string, expected: T)
{
    var reader: Serialization.Read.Xml
    expect reader.startRead(input)
    let value = expect reader.readNative!{T}()
    Swag.require(value == expected)
    Swag.require(reader.stream.position() == input.count - 1)
    Swag.require(reader.stream.peekU8() == '<')
}

func xmlRejectsOverflow!{T}(input: string)->bool
{
    var reader: Serialization.Read.Xml
    expect reader.startRead(input)
    var outcome: Swag.Error
    discard catch reader.readNative!{T}() into outcome
    return outcome.value() != null
}

func xmlAssertIntegerOverflow!{T}(token: string)
{
    const Prefix = " \r\n\t"
    var input: String = Prefix
    input.append(token)
    input.append("<")
    var reader: Serialization.Read.Xml
    expect reader.startRead(input.toSlice())
    var outcome: Swag.Error
    discard catch reader.readNative!{T}() into outcome
    let error = outcome.value()
    Swag.require(error is Errors.SyntaxError, token)
    Swag.require(Errors.message(error) == "XML number is outside the range of its type", token)
    let syntax = assume cast(*const Errors.SyntaxError, error)
    Swag.require(syntax.seek == Prefix.count and syntax.line == 2 and syntax.col == 2, token)
    Swag.require(reader.stream.position() == Prefix.count and reader.stream.peekU8() == token[0], token)
}

#test
{
    xmlAssertNative(" 1.5<", 1.5_f32)
    xmlAssertNative(" 1.000000059604644775390626<", cast #bit (f32, 0x3F800001_u32))
    xmlAssertNative(" 7.00649232162408536e-46<", cast #bit (f32, 1_u32))
    xmlAssertNative(" -2.5<", -2.5_f64)
    xmlAssertNative(" -7<", -7_s8)
    xmlAssertNative(" -700<", -700_s16)
    xmlAssertNative(" -70000<", -70000_s32)
    xmlAssertNative(" -7000000000<", -7000000000_s64)
    xmlAssertNative(" 250<", 250_u8)
    xmlAssertNative(" 65000<", 65000_u16)
    xmlAssertNative(" 4000000000<", 4000000000_u32)
    xmlAssertNative(" 18000000000000000000<", 18000000000000000000_u64)
}

// Direct signed and unsigned reads accept decimal boundaries and older spellings.
#test
{
    xmlAssertNative("\t7<", 7_s64)
    xmlAssertNative(" -42<", -42_s64)
    xmlAssertNative(" 123<", 123_s64)
    xmlAssertNative("\r\n-12345678<", -12345678_s64)
    xmlAssertNative(" 9223372036854775807<", Swag.S64.Max)
    xmlAssertNative(" -9223372036854775808<", Swag.S64.Min)
    xmlAssertNative(" +7<", 7_s64)
    xmlAssertNative(" 0008<", 8_s64)

    xmlAssertNative(" 0<", 0_u64)
    xmlAssertNative(" 42<", 42_u64)
    xmlAssertNative(" 123<", 123_u64)
    xmlAssertNative("\r\n123456789<", 123456789_u64)
    xmlAssertNative(" 18446744073709551615<", Swag.U64.Max)
    xmlAssertNative(" 0009<", 9_u64)
    xmlAssertNative(" 0xff<", 255_u64)
    xmlAssertNative(" 0b11<", 3_u64)
}

#test
{
    let culture = Globalization.currentCulture()
    let previousNumberFmt = culture.numberFormat
    defer culture.numberFormat = previousNumberFmt
    culture.numberFormat = Globalization.CultureInfo.fromName("fr-FR").numberFormat

    xmlAssertNative(" 1.5<", 1.5_f32)
    xmlAssertNative(" -2.5<", -2.5_f64)
    Swag.require(culture.numberFormat.decimalSeparator == ',')
}

// Numeric overflow must fail instead of returning the parser's saturated value.
#test
{
    Swag.require(xmlRejectsOverflow!{u8}("256<"))
    Swag.require(xmlRejectsOverflow!{s8}("-129<"))
    xmlAssertIntegerOverflow!{s64}("9223372036854775808")
    xmlAssertIntegerOverflow!{s64}("-9223372036854775809")
    xmlAssertIntegerOverflow!{u64}("18446744073709551616")
    Swag.require(xmlRejectsOverflow!{f32}("1e39<"))
    Swag.require(xmlRejectsOverflow!{f32}("-1e39<"))
    Swag.require(xmlRejectsOverflow!{f64}("1e309<"))
    Swag.require(xmlRejectsOverflow!{f64}("-1e309<"))
}
