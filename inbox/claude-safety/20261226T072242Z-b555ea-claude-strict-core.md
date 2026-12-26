Same subject, next causes.
(4) Swag.drop(ptr) in a generic 'where drops T where never writes' is refused when T is a struct with a String ('call to a function without a name conflicts'), though the end of T writes nothing, and beside 'drops T' the clause says nothing of it.
#global #[Swag.StrictSafety]
#global public
using Core

struct Thing
{
    text: String
    list: Array!{String}
}

func releases!{T}(ptr: *T)
    where ends ptr
    where drops T
    where never writes
{
    Swag.drop(ptr)
}

func usesHolder(list: *Thing)
    where ends list
    where drops Thing
{
    releases(list)
}
(5) A strict generic is refused in the instance of a type of a source that is NOT strict, whose pointer field has no mark: ''.other' still shows storage that releaseBytes ended'. So each program that is not strict would get errors inside core. Two sources.
#global public
using Core

// This source is not strict, so that its field has no mark.
struct PlainNode
{
    other: maybe *PlainNode
    count: u32
}
#global #[Swag.StrictSafety]
#global public
using Core

// A strict generic function is refused in the instance of a type of a source that is not strict. Nothing reads the field after the end of its object.
func releaseBytes(buffer: *void)
    where ends buffer
{
    discard buffer
}

func releases!{T}(ptr: *T)
    where ends ptr
    where drops T
{
    Swag.drop(ptr)
    releaseBytes(ptr)
}

func usesIt(node: *PlainNode)
    where ends node
    where drops PlainNode
{
    releases(node)
}
(6) A question: Own.opDrop calls delete(address, type), which runs an opDrop found at run time. 'never writes' cannot be proven there, though Own.create already refuses what would break it (hiddenBy). Which form do you want: a trusted block that covers an effect, or an attribute for this function alone?
(7) The message names a field without its object ('.lzCodeBufAddr' still shows storage) in a generic that has no such name: an error in an instance should say for which T.
