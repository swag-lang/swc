#global private

var dropped: u32
var sum:     u32

#[Swag.NoCopy]
struct Item
{
    value = 7_u32
}

impl Item
{
    mtd opDrop() { dropped += 1
        sum += .value }
}

#test
{
    dropped = 0
    sum     = 0
    scope
    {
        var items: [3] Item
        for ref item in items
        {
            item.value = 1
        }
    }
    Swag.require(dropped == 3)
    Swag.require(sum == 3)
}

alias Grid = [2][3] Item

func leaveArrayScope(early: bool)
{
    var items: Grid
    if early
    {
        return
    }
    items[1][2].value = 9
}

#test
{
    dropped = 0
    sum     = 0
    leaveArrayScope(true)
    Swag.require(dropped == 6 and sum == 42)
    leaveArrayScope(false)
    Swag.require(dropped == 12 and sum == 86)
}

struct ArrayFailure {}

func failArrayScope() fail
{
    var items: [4] Item
    fail ArrayFailure{}
}

#test
{
    dropped = 0
    sum     = 0
    var errorOutcome: Swag.Error
    catch failArrayScope() into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error != null and (error is ArrayFailure))
    Swag.require(dropped == 4 and sum == 28)
}
