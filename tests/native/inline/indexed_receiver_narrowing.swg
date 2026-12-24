#global private

#test
{
    var items: [2] InlineIndexedReceiverNarrowing.Item
    items[0].storage[0] = 11
    items[1].storage[0] = 22
    items[0].buffer     = cast([*] u8, ref items[0].storage[0])
    items[1].buffer     = cast([*] u8, ref items[1].storage[0])

    items[1].clearFirst()

    Swag.require(items[0].storage[0] == 11)
    Swag.require(items[1].storage[0] == 0)
}
