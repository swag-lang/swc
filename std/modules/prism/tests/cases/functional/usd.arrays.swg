#global private

using Core

// Long arrays are read and written in parallel runs. The general reader, which a comment in the
// array calls for, says what they hold and how they fail.

const ArrayTypes = ["int[]", "uint[]", "int64[]", "uint64[]", "uchar[]", "half[]", "float[]", "double[]", "half2[]", "float3[]",
                    "double4[]", "int2[]", "quath[]", "quatf[]", "quatd[]", "matrix2d[]", "matrix3d[]", "matrix4d[]"]

struct NumberSource
{
    state:      u64 = 1
    isFloat:    bool
    isUnsigned: bool
}

impl NumberSource
{
    mtd next(count: u64)->u64
    {
        .state = .state * #wrap 6364136223846793005 + #wrap 1442695040888963407
        return (.state >> 33) % count
    }

    // Returns a number in one of the forms a document can have.
    mtd number()->String
    {
        let sign = not .isUnsigned and .next(2) != 0 ? "-" : ""
        if not .isFloat
        {
            return String.join(sign, Format.toString("%", .next(.isUnsigned ? 256 : 1 << 30)).toString())
        }

        switch .next(12)
        {
        case 0:  return String.join(sign, "inf")
        case 1:  return "nan"
        case 2:  return String.join(sign, Format.toString("%", .next(1000)).toString(), "e", Format.toString("%", .next(40)).toString())
        case 3:  return String.join(sign, Format.toString("%", .next(10)).toString(), ".", Format.toString("%", .next(100000)).toString(), "E-", Format.toString("%", .next(330)).toString())
        case 4:  return String.join(sign, "0.", Format.toString("%", .next(1 << 30)).toString(), Format.toString("%", .next(1 << 30)).toString(), Format.toString("%", .next(1 << 30)).toString())
        case 5:  return String.join(sign, Format.toString("%", .next(1 << 30)).toString(), Format.toString("%", .next(1 << 30)).toString(), Format.toString("%", .next(1 << 30)).toString())
        case 6:  return String.join(sign, ".", Format.toString("%", .next(1000)).toString())
        case 7:  return String.join(sign, Format.toString("%", .next(5)).toString())
        default: return String.join(sign, Format.toString("%", .next(3000)).toString(), ".", Format.toString("%", .next(10000000)).toString())
        }
    }

    mtd space(output: *String)
    {
        const Spaces = [" ", " ", " ", "", "  ", "\n", "\t", "\r\n"]
        deref output += Spaces[.next(Spaces.count)]
    }

    mtd put(output: *String, text: string)
    {
        .space(output)
        deref output += text
    }

    // Returns the elements of an array of `type`, without the brackets.
    mtd elements(type: Usd.ValueType, count: u64)->String
    {
        var result: String
        let layout   = Usd.elementLayout(type)
        let isMatrix = type == .Matrix2d or type == .Matrix3d or type == .Matrix4d
        let rows     = type == .Matrix2d ? 2_u64 : type == .Matrix3d ? 3_u64 : type == .Matrix4d ? 4_u64 : 1_u64
        for index in count
        {
            if index
            {
                .put(ref result, ",")
            }

            if isMatrix
            {
                .put(ref result, "(")
            }

            for row in rows
            {
                if row
                {
                    .put(ref result, ",")
                }

                if layout.count > 1
                {
                    .put(ref result, "(")
                }

                for column in layout.count / rows
                {
                    if column
                    {
                        .put(ref result, ",")
                    }

                    .put(ref result, .number())
                }

                if layout.count > 1
                {
                    .put(ref result, ")")
                }
            }

            if isMatrix
            {
                .put(ref result, ")")
            }
        }

        .space(ref result)
        return result
    }
}

func readArray(typeName, elements: string)->Usd.Value fail
{
    let text  = String.join("#usda 1.0\ndef \"A\" { ", typeName, " a = [", elements, "] }\n")
    var layer = try Usd.readText(text.toSlice(), "test.usda")
    return #move layer.prims[1].properties[0].value
}

// Returns the packed elements, or the message of the failure in `message`.
func readBytes(typeName, elements: string, message: *String)->Array!{u8}
{
    let value = catch readArray(typeName, elements) as e
    {
        deref message = Errors.message(e)
        return {}
    }

    return value.bytes
}

// Requires `elements` to read, or to fail, as the general reader has it.
func requireSameReading(typeName, elements: string)
{
    var expected: String
    var found:    String
    let general = readBytes(typeName, String.join("/**/", elements), ref expected)
    let plain   = readBytes(typeName, elements, ref found)
    Swag.require(found == expected)
    Swag.require(plain.toSlice() == general.toSlice())
}

func sourceFor(typeName: string)->NumberSource
{
    var result: #returntype
    result.isFloat    = not Utf8.startsWith(typeName, "int") and not Utf8.startsWith(typeName, "u")
    result.isUnsigned = Utf8.startsWith(typeName, "u")
    return result
}

// Every type and every form of number reads the same in one run or several.
#test
{
    for typeName in ArrayTypes
    {
        let type   = Usd.valueTypeOf(typeName).type
        var source = sourceFor(typeName)
        for count in [1_u64, 2, 100, 12000]
        {
            let elements = source.elements(type, count)
            let value    = expect readArray(typeName, elements)
            Swag.require(value.count() == count)
            requireSameReading(typeName, elements)
        }
    }
}

// A damaged array fails at the same place with the same words, wherever the damage is.
#test
{
    const Damages = [",", ")", "(", "]", "x", "-", ".", "[", " ", "#", "\"", "99999999999999999999", "e"]
    for typeName in ["int[]", "float3[]", "double[]", "matrix2d[]"]
    {
        var source   = sourceFor(typeName)
        let elements = source.elements(Usd.valueTypeOf(typeName).type, 9000)
        requireSameReading(typeName, String.join(elements, ","))
        for damage in Damages
        {
            let at = source.next(elements.count)
            requireSameReading(typeName, String.join(elements[until at], damage, elements[at to]))
            requireSameReading(typeName, String.join(elements[until at], damage, elements[at + 1 to]))
        }
    }

    // The integers of each type stop at its limits.
    for edge in ["2147483647", "-2147483648", "2147483648", "-2147483649", "4294967295", "4294967296", "-1", "-0",
                 "9223372036854775807", "9223372036854775808", "-9223372036854775808", "-9223372036854775809",
                 "18446744073709551615", "18446744073709551616", "255", "256", "1.5", "1e2", "", "+1", "0x1"]
    {
        for typeName in ["int[]", "uint[]", "int64[]", "uint64[]", "uchar[]", "double[]"]
        {
            requireSameReading(typeName, edge)
            requireSameReading(typeName, String.join("1, ", edge, ", 2"))
        }
    }
}

// A text array cannot decode to more than the limit, and a cancelled one stops.
#test
{
    var source    = NumberSource{isFloat: true}
    var text      = String.join("#usda 1.0\ndef \"A\" { double[] a = [", source.elements(.Double, 20000), "] }\n")
    var isRefused = false
    discard catch Usd.readText(text.toSlice(), "test.usda", {maxValueBytes: 100000}) as e
    {
        isRefused = e is Errors.OverflowError
    }

    Swag.require(isRefused)

    var task: Swag.Task!{bool}
    let self = ref task
    task.submit(func|self, ref text|()->bool
    {
        self.cancel()
        discard catch Usd.readText(text.toSlice(), "test.usda") as e
        {
            return e is ImportCancelledError
        }

        return false
    })
    Swag.require(expect task.take())
}

// What the writer makes of a long array reads back to the same bits.
#test
{
    for typeName in ArrayTypes
    {
        let type = Usd.valueTypeOf(typeName).type
        let kind = Usd.elementLayout(type).kind
        var value: Usd.Value
        value.type    = type
        value.isArray = true
        value.bytes.resize(20000 * Usd.elementLayout(type).count * Usd.componentSize(kind))
        var source = NumberSource{}
        for ref byte in value.bytes
        {
            deref byte = cast(u8, source.next(256))
        }

        // The payload of a NaN has no text.
        for index in value.bytes.count / Usd.componentSize(kind) where not Math.isFinite(value.number(index))
        {
            Memory.clear(ref value.bytes[index * Usd.componentSize(kind)], Usd.componentSize(kind))
        }

        var layer = Usd.Layer.create()
        layer.prims[layer.addPrim(0, "A", "")].addAttribute("a", typeName, value)
        let text = expect Usd.writeText(layer)
        let read = expect Usd.readText(text.toSlice(), "test.usda")
        Swag.require(read.prims[1].properties[0].value.bytes.toSlice() == value.bytes.toSlice())
    }
}
