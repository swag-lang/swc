#global private

// Regression: an array compared with '==' must give the answer its ELEMENTS give.
//
// The aggregate compare path reinterpreted the whole array as storage, so an array of
// 'string', of slices, or of structs owning an 'opEquals' answered a different question
// than a single element did: two 'string' elements viewing equal bytes at different
// addresses compared 'true' one by one and 'false' as an array. A struct holding such an
// array inherited the same disagreement.
//
// Every case forces RUNTIME, memory-backed operands through 'Swag.Optimize(false)' helpers,
// so neither Sema folding nor the optimizer can answer before code generation does.

struct Holder
{
    names: [2] string
    tag:   s32
}

#[Swag.Optimize(false)]
func viewText(buffer: [*] const u8, count: u64)->string => cast(string, Swag.makeSlice(buffer, count))

#[Swag.Optimize(false)]
func viewBytes(buffer: [*] const u8, count: u64)->[..] const u8 => Swag.makeSlice(buffer, count)

#[Swag.Optimize(false)]
func eqNames(a, b: [2] string)->bool => a == b
#[Swag.Optimize(false)]
func neNames(a, b: [2] string)->bool => a != b
#[Swag.Optimize(false)]
func eqGrid(a, b: [2, 2] string)->bool => a == b
#[Swag.Optimize(false)]
func eqViews(a, b: [2] [..] const u8)->bool => a == b
#[Swag.Optimize(false)]
func eqHolder(a, b: Holder)->bool => a == b

// Two distinct buffers holding the same bytes, so a view comparison and a storage
// comparison cannot agree by accident.
var g_left:  [3] u8 = ['a', 'b', 'c']
var g_right: [3] u8 = ['a', 'b', 'c']
var g_other: [3] u8 = ['a', 'b', 'z']

// A 'string' element compares the content it views, like a bare 'string' does.
#test
{
    let left  = viewText(cast([*] const u8, ref g_left[0]), 3)
    let right = viewText(cast([*] const u8, ref g_right[0]), 3)
    let other = viewText(cast([*] const u8, ref g_other[0]), 3)
    let short = viewText(cast([*] const u8, ref g_left[0]), 2)

    Swag.require(left == right)
    Swag.require(eqNames([left, left], [right, right]))
    Swag.require(not eqNames([left, left], [right, other]))
    Swag.require(not eqNames([left, left], [short, right]))
    Swag.require(not neNames([left, left], [right, right]))
    Swag.require(neNames([left, left], [right, other]))
}

// A second dimension keeps the element comparison.
#test
{
    let left  = viewText(cast([*] const u8, ref g_left[0]), 3)
    let right = viewText(cast([*] const u8, ref g_right[0]), 3)
    let other = viewText(cast([*] const u8, ref g_other[0]), 3)

    var same:      [2, 2] string = [[left, left], [left, left]]
    var equal:     [2, 2] string = [[right, right], [right, right]]
    var different: [2, 2] string = [[right, right], [right, other]]

    Swag.require(eqGrid(same, equal))
    Swag.require(not eqGrid(same, different))
}

// A slice element compares its content, like a bare slice does.
#test
{
    let left  = viewBytes(cast([*] const u8, ref g_left[0]), 3)
    let right = viewBytes(cast([*] const u8, ref g_right[0]), 3)
    let other = viewBytes(cast([*] const u8, ref g_other[0]), 3)

    Swag.require(left == right)
    Swag.require(eqViews([left, left], [right, right]))
    Swag.require(not eqViews([left, left], [right, other]))
}

// A struct holding such an array asks the array, which asks its elements.
#test
{
    let left  = viewText(cast([*] const u8, ref g_left[0]), 3)
    let right = viewText(cast([*] const u8, ref g_right[0]), 3)
    let other = viewText(cast([*] const u8, ref g_other[0]), 3)

    Swag.require(eqHolder(Holder{[left, left], 7}, Holder{[right, right], 7}))
    Swag.require(not eqHolder(Holder{[left, left], 7}, Holder{[right, right], 8}))
    Swag.require(not eqHolder(Holder{[left, left], 7}, Holder{[right, other], 7}))
}
