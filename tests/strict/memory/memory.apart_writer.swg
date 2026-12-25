#global #[Swag.StrictSafety]
#global private
using Core

// Right: a text of an object, given to a writer whose clause ends the list that it writes in. The callers show that the two are apart.
struct Writer
{
    #[Swag.View]
    output: maybe *Array!{u8}
}

struct Node
{
    name: String
}

impl Writer
{
    mtd write(text: string)
        where ends .output.buffer
    {
        discard text.count
        .output!.add(1)
    }
}

impl Node
{
    mtd const serialize(writer: *Writer)
        where ends writer.output.buffer
    {
        writer.write(.name.toString())
    }
}
