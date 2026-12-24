#global internal
#global namespace Semantic

using Core

// What an allocator knows of its blocks, which every allocation and every end can change.
//
// `never writes` leaves this state out, since a value that ends gives its memory back. So nothing is known of it after a call, and
// no signature can have a condition on it.

// Notes that the program goes through an object that implements `Swag.IAllocator` to one of its fields.
func markAllocator(body: *Body, subject: Operand)
{
    let program   = body.program
    let allocator = findAllocator(program)
    if allocator != 0 and implementerOf(program, subject.type, allocator, 0).type != Native.Invalid
    {
        body.builder.marks.allocators.add({cast(u32, body.builder.target.code.count), subject.first, subject.bits, body.sizeOf(subject.type)})
    }
}
