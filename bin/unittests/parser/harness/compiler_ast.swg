#global private

func parseCompilerAstBlock()
{
    #ast
    {
        var value = 1
        return "let generated = 2"
    }
}

struct ParseCompilerAstMembers!{T}
{
    #ast
    {
        var typeInfo = #typeof(T)
        return "field: s32"
    }
}
