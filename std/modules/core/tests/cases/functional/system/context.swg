#global #[Swag.StrictSafety]
#global private

func pushContextRestoresAfterContinue()->bool
{
    let base   = Swag.getContext()
    var pushed = deref base
    pushed.user0 = 0xC071E

    var reachedTail = 0
    for index in 4
    {
        if Swag.getContext() != base or Swag.getContext().user0 != base.user0
        {
            return false
        }

        System.pushContext(pushed)
        {
            if Swag.getContext().user0 != pushed.user0
            {
                return false
            }

            if index != 3
            {
                continue
            }
        }

        reachedTail += 1
        if Swag.getContext() != base or Swag.getContext().user0 != base.user0
        {
            return false
        }
    }

    return reachedTail == 1 and Swag.getContext() == base and Swag.getContext().user0 == base.user0
}

func pushContextRestoresAfterBreak()->bool
{
    let base   = Swag.getContext()
    var pushed = deref base
    pushed.user0 = 0xBEEA

    var iterations = 0
    for _ in 5
    {
        if Swag.getContext() != base or Swag.getContext().user0 != base.user0
        {
            return false
        }

        System.pushContext(pushed)
        {
            if Swag.getContext().user0 != pushed.user0
            {
                return false
            }

            iterations += 1
            break
        }
    }

    return iterations == 1 and Swag.getContext() == base and Swag.getContext().user0 == base.user0
}

func pushContextRestoresAfterReturn()->bool
{
    let base   = Swag.getContext()
    var pushed = deref base
    pushed.user0 = 0xCA11EE

    System.pushContext(pushed)
    {
        if Swag.getContext().user0 != pushed.user0
        {
            return false
        }

        return true
    }
}

func failsInContext(cxt: Swag.Context) fail
{
    System.pushContext(cxt)
    {
        fail Errors.BadParameterError{"raised in a pushed context"}
    }
}

func pushContextGivesErrorToCaller()->bool
{
    let base   = Swag.getContext()
    var pushed = deref base
    var caught = false
    catch failsInContext(pushed)
    {
        let error = unwrap Swag.getContext().curError
        caught = error is Errors.BadParameterError
    }

    return caught and Swag.getContext() == base
}

#test
{
    Swag.require(pushContextRestoresAfterContinue())
    Swag.require(pushContextRestoresAfterBreak())
    Swag.require(pushContextGivesErrorToCaller())

    let base      = Swag.getContext()
    let baseUser0 = base.user0
    Swag.require(pushContextRestoresAfterReturn())
    Swag.require(Swag.getContext() == base)
    Swag.require(Swag.getContext().user0 == baseUser0)
}
