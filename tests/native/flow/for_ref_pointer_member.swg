#global private

struct RefPointerOperation
{
    started: bool
}

struct RefPointerPreview
{
    using operation: RefPointerOperation
}

#test
{
    var preview = RefPointerPreview{operation: {started: true}}
    var previews: [1] *RefPointerPreview = [ref preview]
    var count   = 0
    for ref entry in previews
    {
        if (deref entry).started
        {
            count += 1
        }
    }
    Swag.require(count == 1)
}
