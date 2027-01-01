#global private

using Swag

// Resolving this field is the first need for the full runtime in this test file.
struct AllocatorHolder
{
    allocator: Allocator
}

#test
{
    var holder: AllocatorHolder
    holder.allocator.setup()
    holder.allocator.release()
}
