#global private

struct Owner
{
    drops: *u32
    text:  string
}

impl Owner
{
    mtd opDrop() { deref .drops += 1 }
}

#[Swag.NoInline]
func buildOwner(drops: *u32)->Owner => {drops, text: "owned"}

#[Swag.NoInline]
func length(owner: Owner)->u64 => owner.text.count

#[Swag.NoInline]
func lengthInBlock(drops: *u32)->u64
{
    return length(buildOwner(drops))
}

#[Swag.NoInline]
func lengthInExpression(drops: *u32)->u64 => length(buildOwner(drops))

#[Swag.NoInline]
func buildFromBorrow(owner: Owner, drops: *u32)->Owner => {drops, text: owner.text}

#[Swag.NoInline]
func ownerInExpression(operandDrops, resultDrops: *u32)->Owner => buildFromBorrow(buildOwner(operandDrops), resultDrops)

#test
{
    var drops: u32
    Swag.require(lengthInBlock(ref drops) == 5)
    Swag.require(drops == 1)
    Swag.require(lengthInExpression(ref drops) == 5)
    Swag.require(drops == 2)
}

#test
{
    var operandDrops: u32
    var resultDrops:  u32
    scope
    {
        let owner = ownerInExpression(ref operandDrops, ref resultDrops)
        Swag.require(operandDrops == 1)
        Swag.require(resultDrops == 0)
        Swag.require(owner.text == "owned")
    }
    Swag.require(resultDrops == 1)
}
