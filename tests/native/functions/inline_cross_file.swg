#global private

#[Swag.NoInline]
func source()->s32 => 20

#[Swag.NoInline]
func createValue(value: s32)->s32 => InlineCrossFile.Factory.create!{s32}(value)

struct TextEvent { text: InlineCrossFile.Text }
struct TextItem { text: InlineCrossFile.TextTarget }

func assignText(item: *TextItem, event: *TextEvent)
{
    item.text = event.text
}

#test
{
    let value = source()
    Swag.require(InlineCrossFile.nested(value) == 42)
    Swag.require(InlineCrossFile.identity(value) == 20)
    Swag.require(InlineCrossFile.withCallback(value) == 60)
    Swag.require(createValue(value) == 23)
    var event = TextEvent{InlineCrossFile.Text{"abc".buffer, 3}}
    var item: TextItem
    assignText(ref item, ref event)
    Swag.require(item.text.count == 3)

    let a          = InlineCrossFile.Vector!{s32}{value, 3}
    let b          = InlineCrossFile.Vector!{s32}{2, 5}
    let sum        = a + b
    let difference = a - b
    Swag.require(sum.x == 22 and sum.y == 8)
    Swag.require(difference.x == 18 and difference.y == -2)

    var values = [10, 20, 30]
    let bias   = 2
    InlineCrossFile.forEachMutable(values, func|bias|(element: *s32) { deref element += bias })
    Swag.require(values[0] == 12 and values[1] == 22 and values[2] == 32)
    var buffer = InlineCrossFile.Buffer!{s32}{ref values[0]}
    buffer[1] += 7
    Swag.require(buffer[1] == 29 and values[1] == 29)
}
