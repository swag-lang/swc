#global private

#[Swag.Macro]
func breakAsContinue(stmt: #code)
{
    #inject(stmt, break = continue)
}

#[Swag.Macro]
func breakAsScopeBreak(stmt: #code)
{
    #inject(stmt, break = break to Outer)
}

#[Swag.Macro]
func continueAsScopeBreak(stmt: #code)
{
    #inject(stmt, continue = break to Outer)
}

#[Swag.Macro]
func remapLoopFlow(stmt: #code)
{
    #inject(stmt, continue = break to Outer, break = continue)
}

#[Swag.Macro]
func runWhen(cond: #code->bool, stmt: #code)
{
    if #inject(cond)
    {
        #inject(stmt)
    }
}

#[Swag.Macro]
func defaultBeforeStmt(value: s32 = 40, stmt: #code)
{
    #inject(stmt)
}

#[Swag.Macro]
func genericCodeValue!{T}(expr: #code->T)->T
{
    return #inject(expr)
}

#[Swag.Macro]
func genericCodeWhen!{T}(cond: #code->T, stmt: #code)
{
    if #inject(cond)
    {
        #inject(stmt)
    }
}

#[Swag.Macro]
func forwardGenericCodeValue(expr: #code->s32)->s32
{
    return genericCodeValue(expr)
}

#[Swag.Macro]
func forwardGenericCodeFlag(expr: #code->bool)->bool
{
    return genericCodeValue(expr)
}

#[Swag.Macro]
func forwardGenericCodeWhen(cond: #code->bool, stmt: #code)
{
    genericCodeWhen(cond, #code {
        #inject(stmt)
    })
}

func semaTest001()
{
    var count = 0
    for _ in 4
    {
        count += 1
        breakAsContinue(#code {
            break
        })
    }

    Swag.assert(count == 4)
}

func semaTest002()
{
    var count = 0
    scope(Outer)
    {
        for _ in 4
        {
            count += 1
            breakAsScopeBreak(#code {
                break
            })
        }

        count = -10
    }

    Swag.assert(count == 1)
}

func semaTest003()
{
    var count = 0
    runWhen(true)
    {
        count += 1
    }

    runWhen(false)
    {
        count = -10
    }

    Swag.assert(count == 1)
}

func semaTest004()
{
    var count = 0
    defaultBeforeStmt()
    {
        count += 1
    }
    Swag.assert(count == 1)
}

func semaTest005()
{
    let value = forwardGenericCodeValue(#code => 42)
    #assert(#typeof(value) == s32)

    let flag = forwardGenericCodeFlag(#code => value == 42)
    #assert(#typeof(flag) == bool)

    var count = 0
    forwardGenericCodeWhen(#code => flag)
    {
        count += 1
    }
    Swag.assert(count == 1)
}

func semaTest006()
{
    var count = 0
    scope(Outer)
    {
        for _ in 4
        {
            count += 1
            remapLoopFlow(#code {
                if count == 1
                {
                    break
                }

                continue
            })

            count = -10
        }

        count = -20
    }

    Swag.assert(count == 2)
}

func semaTest007()
{
    var count = 0
    scope(Outer)
    {
        for _ in 4
        {
            count += 1
            continueAsScopeBreak(#code {
                continue
            })
        }

        count = -10
    }

    Swag.assert(count == 1)
}
