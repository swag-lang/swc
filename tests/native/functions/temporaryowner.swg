#global private

// Each expression leaves its owning temporaries to one place, which drops each of them once.

enum OwnerState: u32
{
    Empty
    Alive
    Dropped
}

var g_Live:   s32     // Owners built or copied and not dropped yet
var g_Misuse: s32     // Copies, drops and reads of an owner already dropped

struct Owner
{
    state: OwnerState
}

impl Owner
{
    mtd opPostCopy()
    {
        g_Live   += cast(s32, .state == .Alive)
        g_Misuse += cast(s32, .state == .Dropped)
    }

    mtd opDrop()
    {
        g_Live   -= cast(s32, .state == .Alive)
        g_Misuse += cast(s32, .state == .Dropped)
        .state   = .Dropped
    }

    #[Swag.NoInline]
    mtd const isAlive()->bool
    {
        g_Misuse += cast(s32, .state == .Dropped)
        return .state == .Alive
    }
}

struct OwnerPair
{
    first:  Owner
    second: Owner
}

#[Swag.NoInline]
func build()->Owner
{
    g_Live += 1
    return {.Alive}
}

#[Swag.Inline]
func buildInline()->Owner
{
    g_Live += 1
    return {.Alive}
}

#[Swag.NoInline]
func buildFallible(succeed: bool)->Owner fail
{
    if not succeed
    {
        fail 17_s32
    }

    g_Live += 1
    return {.Alive}
}

#[Swag.NoInline]
func locate(succeed: bool)->u64 fail
{
    if not succeed
    {
        fail 19_s32
    }

    return 1
}

#[Swag.NoInline]
func isAlive(owner: Owner)->bool => owner.isAlive()

#[Swag.NoInline]
func requireBalanced()
{
    Swag.require(g_Live == 0)
    Swag.require(g_Misuse == 0)
}

// A record literal beside an untyped number is converted to its default field types. The converted
// record takes the owned fields; the source of the conversion does not drop them.

#[Swag.NoInline]
func recordFromLocal()
{
    let owner  = build()
    let record = {owned: owner, rank: 1}
    Swag.require(g_Live == 2)
    Swag.require(record.owned.isAlive() and owner.isAlive())
}

#[Swag.NoInline]
func recordFromCall()
{
    let record = {owned: build(), rank: 1}
    Swag.require(g_Live == 1)
    Swag.require(record.owned.isAlive())
}

#[Swag.NoInline]
func recordNested()
{
    let owner  = build()
    let record = {owned: owner, rank: 1, other: (1, build())}
    Swag.require(g_Live == 3)
    Swag.require(record.owned.isAlive())
}

#[Swag.NoInline]
func recordAssigned()
{
    var record = {owned: build(), rank: 1}
    record = {owned: build(), rank: 2}
    Swag.require(g_Live == 1)
    Swag.require(record.owned.isAlive() and record.rank == 2)
}

#test
{
    recordFromLocal()
    requireBalanced()
    recordFromCall()
    requireBalanced()
    recordNested()
    requireBalanced()
    recordAssigned()
    requireBalanced()
}

// The operand of 'catch' may wrap the fallible call: the value belongs to the 'catch' expression.

#[Swag.NoInline]
func catchLiteral(succeed: bool)->bool => (catch OwnerPair{first: try buildFallible(succeed)} orelse {}).first.isAlive()

#[Swag.NoInline]
func catchLiteralLocal(succeed: bool)->bool
{
    let pair = catch OwnerPair{first: try buildFallible(succeed)} orelse OwnerPair{second: build()}
    Swag.require(g_Live == 1)
    Swag.require(pair.second.isAlive() != succeed)
    return pair.first.isAlive()
}

#[Swag.NoInline]
func catchConditional(useCall, succeed: bool)->bool
{
    let owner = catch (useCall ? try buildFallible(succeed) : build()) orelse {}
    return owner.isAlive()
}

#[Swag.NoInline]
func catchElement(succeed: bool)->bool
{
    let owners: [2] Owner = [build(), build()]
    let owner = catch owners[try locate(succeed)] orelse build()
    Swag.require(g_Live == 3)
    return owner.isAlive()
}

#[Swag.NoInline]
func catchConditionalElement(succeed: bool)->bool
{
    let owners: [2] Owner = [build(), build()]
    let owner = catch (succeed ? owners[try locate(true)] : owners[try locate(false)]) orelse build()
    Swag.require(g_Live == 3)
    return owner.isAlive()
}

#test
{
    for succeed in [true, false]
    {
        Swag.require(catchLiteral(succeed) == succeed)
        requireBalanced()
        Swag.require(catchLiteralLocal(succeed) == succeed)
        requireBalanced()
        Swag.require(catchConditional(true, succeed) == succeed)
        requireBalanced()
        Swag.require(catchConditional(false, succeed))
        requireBalanced()
        Swag.require(catchElement(succeed))
        requireBalanced()
        Swag.require(catchConditionalElement(succeed))
        requireBalanced()
    }
}

// An expanded call and a branch of a conditional leave a temporary, as an ordinary call does.

#[Swag.NoInline]
func passInline()->bool => isAlive(buildInline())

#[Swag.NoInline]
func readInline()->bool => buildInline().isAlive()

#[Swag.NoInline]
func discardInline()
{
    discard buildInline()
    Swag.require(g_Live == 0)
}

#[Swag.NoInline]
func chooseBuilt(useLocal: bool)->bool
{
    let owner = build()
    return isAlive(useLocal ? owner : build())
}

#[Swag.NoInline]
func chooseCaught(useLocal, succeed: bool)->bool
{
    let owner = build()
    return isAlive(useLocal ? owner : catch buildFallible(succeed) orelse build())
}

#test
{
    Swag.require(passInline())
    requireBalanced()
    Swag.require(readInline())
    requireBalanced()
    discardInline()
    requireBalanced()

    for useLocal in [true, false]
    {
        Swag.require(chooseBuilt(useLocal))
        requireBalanced()
        for succeed in [true, false]
        {
            Swag.require(chooseCaught(useLocal, succeed))
            requireBalanced()
        }
    }
}
