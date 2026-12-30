#global #[Swag.StrictSafety]
#global private
using Core

// The forms of the index of a parallel loop.

struct Pixel
{
    r, g, b: u8
    name:    String
}

struct Image
{
    pixels: Array!{Pixel}
    count:  u32
}

func step(count: u32)
{
    var values: [64] u32
    parallel for |ref values, count| index in 8
    {
        for k in count
        {
            values[index * 8 + k] = 1     // swc-expected-error {{strict_err_shared_write}}
        }
    }
}

func afterTheInnerLoop()
{
    var values: [64] u32
    parallel for |ref values| index in 8
    {
        var k = 0_u64
        while k < 8
        {
            k += 1
        }

        values[index * 8 + k] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func indexCut()
{
    var values: [512] u32
    parallel for |ref values| index in 512
    {
        values[cast #wrap (u8, index)] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func divided()
{
    var values: [64] u32
    parallel for |ref values| index in 64
    {
        values[index / 2] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func fromTheNextOne()
{
    var values: [65] u32
    parallel for |ref values| index in 64
    {
        let next = index + 1
        values[next] = values[index]     // swc-expected-error {{strict_err_shared_write}}
    }
}

func throughAPointer()
{
    var values: [8] u32
    parallel for |ref values| index in 8
    {
        let cell = ref values[index]
        deref cell = 1
        let first = ref values[0]
        deref first = 2     // swc-expected-error {{strict_err_shared_write}}
    }
}

func setCell(values: *Array!{u32}, index: u64)
{
    values[index] = 1
}

func throughACall()
{
    var values: Array!{u32}
    values.resize(8)
    parallel for |ref values| index in 8
    {
        setCell(ref values, index)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func neighbourByName(image: *Image)
{
    parallel for |image| index in image.pixels.count
    {
        image.pixels[index].r = image.pixels[0].g     // swc-expected-error {{strict_err_shared_write}}
    }
}

func spawnsInATurn()
{
    var values: [8] u32
    parallel for |ref values| 8
    {
        var group: Swag.TaskGroup
        group.spawn(func|ref values|() { values[0] = 1 })     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesTheContainer()
{
    var values: Array!{u32}
    parallel for |ref values| 8
    {
        values.clear()     // swc-expected-error {{strict_err_shared_write}}
    }
}

func textOfAnElement(names: *Array!{String})
{
    parallel for |names| index in names.count
    {
        names[0].append("a")     // swc-expected-error {{strict_err_shared_write}}
        discard index
    }
}

// Right: the fields of the element of the turn.
func ownFields(image: *Image)
{
    parallel for |image| index in image.pixels.count
    {
        let pixel = ref image.pixels[index]
        pixel.r = pixel.g
        pixel.name.append("a")
        pixel.b = cast(u8, pixel.name.length & 0xFF)
    }
}

// Right: a slice of the elements.
func ownElementOfASlice(values: [..] u32, source: [..] const u32)
{
    parallel for |values, source| index in values.count
    {
        values[index] = source[index] * 2
        if values[index] > 10
        {
            values[index] = 10
        }
    }
}

// Right: from the end.
func reversedElement()
{
    var values: [8] u32
    parallel for |ref values| index in 8
    {
        values[7 - index] = 1
    }
}

// Right: the first and the last of each part.
func ownRows()
{
    var values: [8][16] u32
    parallel for |ref values| row in 8
    {
        for column in 16_u32
        {
            values[row][column] = cast(u32, column)
        }

        values[row][15] += values[row][0]
    }
}

// Right: a local of the turn.
func ownLocals()
{
    parallel for index in 8
    {
        var values: [8] u32
        values[0] = cast(u32, index)
        var names: Array!{String}
        names.add(String.from("a"))
    }
}

// Right: two halves.
func halves()
{
    var values: [16] u32
    let left  = values[0 until 8]
    let right = values[8 until 16]
    parallel for |left, right| index in 8
    {
        left[index] = right[index]
    }
}

// Right: nobody writes.
func reads(values: [..] u32)->u32
{
    var total: Swag.AtomicValue!{u32}
    parallel for |values, ref total| index in values.count
    {
        total.add(values[index] + values[0])
    }

    return total.load()
}
