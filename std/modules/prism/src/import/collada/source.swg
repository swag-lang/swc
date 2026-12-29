#global #[Swag.StrictSafety]
#global namespace Collada

using Core, Core.Math, Prism.Usd

// The values of a `source` element, as its accessor reads them.
struct Source
{
    values: Array!{f32}        // `width` numbers per value, for an array of numbers.
    names:  Array!{string}     // One name or identifier per value, for an array of them.
    width:  u32
    count:  u64
}

impl Source
{
    // Reads the source `element`.
    //
    // The accessor picks numbers out of the array: the parameters without a name are skipped, and an
    // array can be shorter than the accessor says, which then reads fewer values.
    //
    // The source gives numbers, from a `float_array` or an `int_array`. Only a caller that wants the
    // names or identifiers of the source sets `asNames`.
    func read(document: *const Document, element: u32, asNames = false)->Source fail
    {
        var result: #returntype
        let accessor = document.child(document.child(element, "technique_common"), "accessor")
        var array    = accessor == NoElement ? NoElement : document.find(document.attribute(accessor, "source"))
        if array == NoElement or document.parent(array) != element
        {
            array = Source.arrayOf(document, element)
        }

        if array == NoElement
        {
            fail invalidError("COLLADA source \"%\" has no array", shown(document.attribute(element, "id")))
        }

        let isNumeric = document.name(array) == "float_array" or document.name(array) == "int_array"
        if not isNumeric and not asNames
        {
            fail invalidError("COLLADA source \"%\" needs numbers, but holds a <%>", shown(document.attribute(element, "id")), document.name(array))
        }

        if isNumeric
        {
            result.values = try document.floats(array)
        }
        else
        {
            result.names = document.words(array)
        }

        // Without an accessor, each number is a value.
        let total = isNumeric ? result.values.count : result.names.count
        if accessor == NoElement
        {
            result.width = 1
            result.count = total
            return result
        }

        // List the numbers that the named parameters read in each group of `stride`.
        var picked: Array!{u32}
        var size = 0_u32
        for param in document.children(accessor, "param")
        {
            let width = widthOf(document.attribute(param, "type"))
            if document.attribute(param, "name").count
            {
                for index in width
                {
                    picked.add(size + index)
                }
            }

            size += width
            if size > MaxStride
            {
                fail limitError("COLLADA source \"%\" exceeds the limit of % numbers per value", shown(document.attribute(element, "id")), MaxStride)
            }
        }

        let stride = try document.count(accessor, "stride", 1)
        if picked.isEmpty()
        {
            for index in Math.min(stride, MaxStride)
            {
                picked.add(index)
            }
        }

        if stride == 0 or stride > MaxStride or size > stride
        {
            fail invalidError("COLLADA source \"%\" has the invalid stride %", shown(document.attribute(element, "id")), stride)
        }

        let offset = try document.count(accessor, "offset", 0)
        let given  = try document.count(accessor, "count", 0)
        let held   = offset < total ? (total - offset + stride - 1 - picked.back()) / stride : 0
        result.count = Math.min(held, given)
        result.width = isNumeric ? cast(u32, picked.count) : 1
        if stride == picked.count and offset == 0 and isNumeric
        {
            result.values.resize(result.count * stride)
            return result
        }

        var values: Array!{f32}
        var names:  Array!{string}
        for index in result.count
        {
            let first = offset + index * stride
            if not isNumeric
            {
                names.add(result.names[first + picked[0]])
                continue
            }

            for part in picked
            {
                values.add(result.values[first + part])
            }
        }

        result.values = #move values
        result.names  = #move names
        return result
    }

    private func arrayOf(document: *const Document, element: u32)->u32
    {
        for child in document.children(element) where Utf8.endsWith(document.name(child), "_array")
        {
            return child
        }

        return NoElement
    }

    mtd const at(index, part: u64)->f32 => part < .width ? .values[index * .width + part] : 0
    mtd const vector2(index: u64)->Vector2 => {.at(index, 0), .at(index, 1)}
    mtd const vector3(index: u64)->Vector3 => {.at(index, 0), .at(index, 1), .at(index, 2)}

    // Returns a color, opaque when the source has no alpha.
    mtd const color(index: u64)->Vector4 => {.at(index, 0), .at(index, 1), .at(index, 2), .width > 3 ? .at(index, 3) : 1}

    // Returns a matrix, for row vectors.
    mtd const matrix(index: u64)->Matrix4x4 => matrixOf(.values[index * .width until (index + 1) * .width])
}

// Numbers between two values of an accessor.
private const MaxStride = 1024_u32

// Returns how many numbers a parameter of the given type reads.
private func widthOf(type: string)->u32
{
    // `float`, `float3` or `float4x4`.
    var digits: Array!{u32}
    for value in type where Latin1.isDigit(value)
    {
        digits.add(value - '0')
    }

    let isVector = Utf8.startsWith(type, "float") or Utf8.startsWith(type, "int")
    if not isVector or digits.isEmpty() or digits.count > 2
    {
        return 1
    }

    return Math.max(digits[0] * (digits.count == 2 ? digits[1] : 1), 1)
}

// Returns the matrix that 16 numbers give in the order of COLLADA, rows first for column vectors, as
// one for row vectors.
func matrixOf(values: [..] const f32)->Matrix4x4
{
    var result = Matrix4x4.createIdentity()
    if values.count >= 16
    {
        for index in 16
        {
            result.m[index % 4, index / 4] = values[index]
        }
    }

    return result
}
