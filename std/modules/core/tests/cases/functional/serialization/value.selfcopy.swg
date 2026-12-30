#global private

// A value placed in itself: the item or the field gets a copy of the value as it was.
#test
{
    var list = Serialization.Value.array()
    expect list.append(expect Serialization.Value.fromText("the item before"))
    expect list.setItem(0, list)
    let item = expect list.item(0)
    Swag.require(item.valueKind() == .Array and item.count() == 1)
    Swag.require(expect (expect item.item(0)).asText() == "the item before")

    var record = expect Serialization.Value.record(expect Guid128.parse("00112233-4455-6677-8899-aabbccddeeff"), 1)
    expect record.setField(2, expect Serialization.Value.fromText("the field before"))
    expect record.setField(2, record)
    let field = unwrap record.findField(2)
    Swag.require(field.valueKind() == .Record)
    Swag.require(expect (unwrap field.findField(2)).asText() == "the field before")
}
