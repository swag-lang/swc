#global private

struct PointerValueArgumentPayload
{
    x: s32
    y: s32
}

func readPointerValueArgument(value: PointerValueArgumentPayload)->s32
{
    return value.x * 10 + value.y
}

#test
{
    var value = PointerValueArgumentPayload{x: 4, y: 7}
    let ptr   = ref value

    Swag.require(readPointerValueArgument(ptr) == 47)
}
