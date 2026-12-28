#global private

var ExprEvalCount    = 0
var StmtEvalCount    = 0
var DefaultEvalCount = 0

func bumpExpr(value: s32)->s32
{
    ExprEvalCount += 1
    return value
}

func bumpStmt()
{
    StmtEvalCount += 1
}

func bumpDefault()->bool
{
    DefaultEvalCount += 1
    return true
}

#[Swag.Macro]
func sumTwice(expr: #code->s32)->s32
{
    Swag.assert(#stringof(#typeof(expr)) == "#code->s32")
    return #inject(expr) + #inject(expr)
}

#[Swag.Macro]
func repeatStmt(stmt: #code)
{
    Swag.assert(#stringof(#typeof(stmt)) == "#code")
    #inject(stmt)
    #inject(stmt)
}

#[Swag.Macro]
func checkNamed(lhs: s32, rhs: #code->s32)->s32
{
    Swag.assert(#stringof(rhs) == "base + 32")
    return lhs + #inject(rhs)
}

#[Swag.Macro]
func checkDefault(expr: #code->bool = bumpDefault())->bool
{
    Swag.assert(#stringof(#typeof(expr)) == "#code->bool")
    return #inject(expr)
}

#[Swag.Macro]
func consumeForwarded(expr: #code->s32)->s32
{
    Swag.assert(#stringof(expr) == "base + 5")
    return #inject(expr)
}

#[Swag.Macro]
func forward(expr: #code->s32)->s32
{
    return consumeForwarded(expr)
}

#[Swag.Macro]
func forceExpr(expr: #code->s32)->s32
{
    Swag.assert(#stringof(expr) == "base * 3")
    return #inject(expr)
}

#[Swag.Macro]
func runWhen(cond: #code->bool, stmt: #code)
{
    Swag.assert(#stringof(#typeof(cond)) == "#code->bool")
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

// #code expr is injected twice
#test
{
    ExprEvalCount = 0
    Swag.require(sumTwice(bumpExpr(21)) == 42)
    Swag.require(ExprEvalCount == 2)
}

// #code stmt is injected twice
#test
{
    StmtEvalCount = 0
    repeatStmt(#code { bumpStmt() })
    Swag.require(StmtEvalCount == 2)
}

// Named #code param and forwarded injection
#test
{
    let base = 10
    Swag.require(checkNamed(lhs: 10, rhs: base + 32) == 52)
    Swag.require(forward(base + 5) == 15)
    Swag.require(forceExpr(#code => base * 3) == 30)
}

// #code with default parameter value
#test
{
    DefaultEvalCount = 0
    Swag.require(checkDefault())
    Swag.require(DefaultEvalCount == 1)
}

// Conditional injection via inline #code args
#test
{
    StmtEvalCount = 0
    let execute = true
    runWhen(execute, #code { bumpStmt() })
    Swag.require(StmtEvalCount == 1)

    runWhen(false, #code { bumpStmt() })
    Swag.require(StmtEvalCount == 1)
}

// Conditional injection via trailing block
#test
{
    StmtEvalCount = 0
    let execute = true
    runWhen(execute)
    {
        bumpStmt()
    }

    Swag.require(StmtEvalCount == 1)

    runWhen(false)
    {
        bumpStmt()
    }

    Swag.require(StmtEvalCount == 1)
}

// Default runtime arg followed by trailing #code block
#test
{
    StmtEvalCount = 0
    defaultBeforeStmt()
    {
        bumpStmt()
    }
    Swag.require(StmtEvalCount == 1)
}

// break remapped to continue in for loop
#test
{
    var count = 0
    for _ in 4
    {
        count += 1
        breakAsContinue(#code {
            break
        })
    }

    Swag.require(count == 4)
}

// break remapped to continue in element-iteration loop
#test
{
    var count = 0
    var values: [4] s32 = [10, 20, 30, 40]
    for _ in values
    {
        count += 1
        breakAsContinue(#code {
            break
        })
    }

    Swag.require(count == 4)
}

// break remapped to scope break
#test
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

    Swag.require(count == 1)
}

// break and continue both remapped in loop
#test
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

    Swag.require(count == 2)
}

// continue remapped to scope break
#test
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

    Swag.require(count == 1)
}
