#global #[Swag.StrictSafety]

private struct RequireErrorOwner
{
    #[Swag.View]
    drops: maybe *s32
}

private impl RequireErrorOwner
{
    mtd opDrop()
    {
        if let drops = .drops
        {
            deref drops += 1
        }
    }
}

private func ownerUnlessRefused(refused: bool, drops: *s32)->RequireErrorOwner fail
    where result from drops
{
    if refused
    {
        fail Swag.BaseError{"refused"}
    }

    return {drops}
}

#test
{
    func check(refused: bool, reached: *s32) fail
    {
        discard try ownerUnlessRefused(refused, reached)
        deref reached += 10
    }

    // The operand stops at its error, which does not outlive the check.
    var drops, reached: s32
    requireError(try ownerUnlessRefused(true, ref drops))
    requireError(try check(true, ref reached))
    requireError(try ownerUnlessRefused(true, ref drops), Swag.BaseError)
    requireError(try ownerUnlessRefused(true, ref drops), Swag.BaseError, "refused")
    Swag.require(drops == 0)
    Swag.require(reached == 0)
    Swag.require(Swag.getContext().errorIndex == 0)
}
