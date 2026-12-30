#global private

struct SemaNonNullMoveArrayDefault
{
    value: string = "reset"
}

impl SemaNonNullMoveArrayDefault
{
    mtd opDrop() {}
}

struct SemaNonNullMoveReset
{
    value: string = "reset"
}

impl SemaNonNullMoveReset
{
    mtd opDrop() {}
}

alias SemaNonNullMoveArrayElementAlias = SemaNonNullMoveArrayDefault
alias SemaNonNullMoveArrayAlias        = [2] SemaNonNullMoveArrayElementAlias
alias SemaNonNullMoveArrayNestedAlias  = SemaNonNullMoveArrayAlias

func consumeSemaNonNullMoveArray(value: SemaNonNullMoveArrayNestedAlias)->bool
{
    return value[0].value == "call-a" and value[1].value == "call-b"
}

func semaNonNullMoveArrayDefaults()
{
    var initSource: SemaNonNullMoveArrayNestedAlias = [{value: "init-a"}, {value: "init-b"}]
    let initTarget = #move initSource

    var assignSource: [2] SemaNonNullMoveArrayDefault = [SemaNonNullMoveArrayDefault{value: "assign-a"}, SemaNonNullMoveArrayDefault{value: "assign-b"}]
    var assignTarget: [2] SemaNonNullMoveArrayDefault = [SemaNonNullMoveArrayDefault{value: "old-a"}, SemaNonNullMoveArrayDefault{value: "old-b"}]
    assignTarget = #move assignSource

    var callSource: SemaNonNullMoveArrayNestedAlias = [{value: "call-a"}, {value: "call-b"}]
    let callResult = consumeSemaNonNullMoveArray(#move callSource)

    var escapeSource = SemaNonNullMoveReset{value: "explicit"}
    let escapeTarget = #move escapeSource

    #assert(#typeof(initTarget) == #type [2] SemaNonNullMoveArrayDefault)
    #assert(#typeof(assignTarget) == #type [2] SemaNonNullMoveArrayDefault)
    #assert(#typeof(callResult) == bool)
    #assert(#typeof(escapeTarget.value) == string)
}
