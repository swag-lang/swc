#global if #command == Swag.CompilerCommand.Test
#global private

using StaticApi

#test
{
    let copies = supportingLifecycleCopies()
    let moves  = supportingLifecycleMoves()
    let drops  = supportingLifecycleDrops()
    scope
    {
        var values: [2] SupportingLifecycleValue
        values[0].arm()
        values[1] = values[0]
        Swag.require(supportingLifecycleCopies() == copies + 1)

        var moved = #move values[1]
        Swag.require(values[0].isArmed())
        Swag.require(moved.isArmed())
        Swag.require(supportingLifecycleMoves() == moves + 1)
    }
    Swag.require(supportingLifecycleDrops() == drops + 2)
}
