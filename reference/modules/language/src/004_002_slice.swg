#global private
#global #[Swag.StrictSafety]

/**
# Slices in Swag

A slice provides a dynamic view over a contiguous block of memory. Unlike static arrays,
slices can point to different memory regions or subsets of existing data at runtime.

A slice consists of a data pointer and a 'u64' count representing the number of elements.
Copying a slice copies this view, not the elements. It neither owns nor extends
the lifetime of the storage: keep the backing array or owner alive and avoid
operations that reallocate its buffer while the slice is in use.
*/
#test
{
    var a: maybe [..] bool
    #assert(#sizeof(a) == #sizeof(maybe *void) + #sizeof(u64))
}

/**
# Initializing Slices

Slices can be initialized directly with array literals. The slice will reference
the array’s elements.

Use '[]' for an empty slice when the destination names a slice type, including a
typed declaration, a function argument, a parameter default, or a return value.
The empty slice is present and has a count of zero. Without a destination type,
'[]' has no element type to infer.
*/
#test
{
    var a: [..] const u32 = [10, 20, 30, 40, 50]
    Swag.require(a.count == 5)
    Swag.require(a[0] == 10)
    Swag.require(a[4] == 50)

    a = [1, 2]
    Swag.require(a.count == 2)
    Swag.require(a[0] == 1)
    Swag.require(a[1] == 2)
}

func emptySliceCount(values: [..] const u32)->u64        => values.count
func emptySliceDefault(values: [..] const u32 = [])->u64 => values.count
func emptySliceReturn()->[..] const u32 => []

#test
{
    let empty: [..] const u32 = []
    Swag.require(empty.count == 0)
    Swag.require(empty != null)
    Swag.require(emptySliceCount([]) == 0)
    Swag.require(emptySliceDefault() == 0)
    Swag.require(emptySliceReturn().count == 0)
}

/**
# Accessing Slice Data

The '.buffer' intrinsic retrieves the slice’s data address, and '.count' returns
the number of elements.
*/
#test
{
    var a: [..] const u32 = [10, 20, 30, 40, 50]
    let count = a.count
    let addr  = a.buffer

    Swag.require(count == 5)
    #[Swag.Trusted("The five-element slice makes pointer indexes zero and four valid")]
    {
        Swag.require(addr[0] == 10)
        Swag.require(addr[4] == 50)
    }

    a = [1, 2]
    Swag.require(a.count == 2)
}

/**
# Creating Slices with 'Swag.makeSlice'

The 'Swag.makeSlice' intrinsic creates a slice from a pointer and an element count.
*/
#test
{
    var array: [4] u32 = [10, 20, 30, 40]

    #[Swag.Trusted("The pointer starts at array element two, and two elements remain")]
    {
        let slice: [..] u32 = Swag.makeSlice(cast([*] u32, ref array[0]) + 2, 2)
        Swag.require(slice.count == 2)
        Swag.require(slice[0] == 30)
        Swag.require(slice[1] == 40)

        slice[0] = 314
    }
    Swag.require(array[2] == 314)
}

/**
# Slicing Strings

A byte slice over string storage has type '[..] const u8': the elements are
read-only. This 'const' qualifies the viewed data, independently of whether the
slice binding uses 'let' or 'var'. A range applied directly to a string returns
a string view.
*/
#test
{
    let str = "string"
    #[Swag.Trusted("The string literal has six bytes, and the slice takes its first two")]
    {
        let strSlice: [..] const u8 = Swag.makeSlice(str.buffer, 2)
        Swag.require(strSlice[0] == 's')
        Swag.require(strSlice[1] == 't')
    }
}

/**
# Slicing with a Range

Indexing with a range creates a slice directly. The range uses the same 'to' and 'until'
keywords as a 'for' loop; '[..]' is the slice **type**, not the range operator.
*/
#test
{
    let str   = "string"
    let slice = str[1 to 3]
    Swag.require(slice == "tri")
}

/**
# Inclusive and Exclusive Slicing

'until' excludes the upper bound. Use it when the end is a count or the start of the
next slice. 'to' includes the upper bound. An included end of 'Swag.U64.Max' has no
following boundary and causes an overflow error.
*/
#test
{
    let str   = "string"
    let slice = str[1 until 3]
    Swag.require(slice == "tr")
}

/**
# Empty Slices

An 'until' range whose bounds are equal selects nothing and produces an empty slice.

Slicing differs from looping here. A loop asks whether an index is still within a range, so
an inverted range simply runs zero times. A slice asks for a **length**, and an inverted range
has none, so it is reported: constant bounds at compile time, computed ones by the
'Swag.Safety(.BoundCheck)' guard, which also checks that the upper bound stays inside the
source. Where that guard is off, the count is clamped to zero rather than wrapping, so a slice
never describes more memory than its source holds.
*/
#test
{
    let str   = "string"
    let empty = str[3 until 3]
    Swag.require(empty.count == 0)
    Swag.require(empty == "")

    let values = [10, 20, 30]
    Swag.require(values[0 until 0].count == 0)
    Swag.require(values[3 until 3].count == 0)
}

/**
# Slicing to the End

Omitting the upper bound creates a slice extending to the end of the sequence.
*/
#test
{
    let str   = "string"
    let slice = str[2 to]
    Swag.require(slice == "ring")
}

/**
# Slicing from the Start

Omitting the lower bound starts the slice from index 0.
*/
#test
{
    let str = "string"

    let slice = str[to 2]
    Swag.require(slice == "str")

    let slice1 = str[until 2]
    Swag.require(slice1 == "st")
}

/**
# Slicing Arrays

Arrays can be sliced the same way as strings.
*/

#test
{
    let arr   = [10, 20, 30, 40]
    let slice = arr[2 to 3]
    Swag.require(slice[0] == 30)
    Swag.require(slice[1] == 40)
    Swag.require(slice.count == 2)
    let slice1 = arr[to]
    Swag.require(slice1.count == arr.count)
}

/**
# Slicing a Slice

A slice can be further sliced to produce another slice.
*/

#test
{
    let arr    = [10, 20, 30, 40]
    let slice1 = arr[1 to 3]
    Swag.require(slice1[0] == 20)
    Swag.require(slice1[1] == 30)
    Swag.require(slice1[2] == 40)
    let slice2 = slice1[1 to 2]
    Swag.require(slice2[0] == 30)
    Swag.require(slice2[1] == 40)
}

/**
# Transforming a Pointer into a Slice

A pointer can be transformed into a slice by specifying a range.
*/

#test
{
    var arr   = [10, 20, 30, 40]
    #[Swag.Trusted("The pointer names element two, and the fixed array has two more elements")]
    {
        let ptr   = cast([*] s32, ref arr[2])
        let slice = ptr[0 to 1]
        Swag.require(slice[0] == 30)
        Swag.require(slice[1] == 40)
        Swag.require(slice.count == 2)
    }
}

/**
# Comparing Slices

'==' asks what a slice holds, not where it points. Two slices are equal when they have the
same count and the same elements, so a copy into other storage compares equal to its
source, and a shorter view over the same storage does not.

Comparing against 'null' is the one exception: it asks whether the slice has any storage at
all, which is what a '?' slice records.
*/

#test
{
    var source: [4] u8 = [1, 2, 3, 4]
    var copy:   [4] u8 = [1, 2, 3, 4]

    let whole = source[to]
    let other = copy[to]
    Swag.require(whole.buffer != other.buffer)
    Swag.require(whole == other)

    let head = source[to 2]
    Swag.require(whole.buffer == head.buffer)
    Swag.require(whole != head)

    let missing: maybe [..] const u8 = null
    Swag.require(missing == null)
}

/**
# Viewing the Bytes of a Slice

A cast shows the same memory with smaller elements, and counts them: a slice of two 'u32'
gives eight bytes. The other way is refused, as the last bytes could be too few for one
more element.
*/

#test
{
    let words: [..] const u32 = [1, 2]
    let bytes = cast([..] const u8, words)
    Swag.require(bytes.count == 8)
    Swag.require(bytes[4] == 2)
}
