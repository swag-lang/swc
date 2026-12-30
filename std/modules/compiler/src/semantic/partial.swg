#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Lists the functions whose code is not whole: they have an error, or use something that has one.
//
// An error can come after the code is written, from the analysis of its values. It is then looked for in the text
// of the function.
func brokenFunctions(program: *const Program)->Array!{u32}
{
    var result: #returntype
    for ref info in program.functions where info.target != NoValue
    {
        if info.bodyState == .Failed or hasErrorInside(program, info)
        {
            result.add(info.target)
        }
    }

    return result
}

private func hasErrorInside(program: *const Program, info: FunctionInfo)->bool
{
    let unit = ref program.units[info.unit]
    if info.node == 0 or unit.isOwn or not unit.diagnostics().hasErrors()
    {
        return false
    }

    var first, last = 0_u32
    let tree        = program.treeOf(info.unit)
    let body        = tree.kindOf(info.node) == .FunctionDecl ? tree.child(info.node, Slot.FunctionDecl.Body) : info.node
    program.extentOf(info.unit, body != 0 ? body : info.node, ref first, ref last)
    let tokens = ref unit.syntax.tokens.items
    let start  = tokens[first].start
    let end    = tokens[last].start
    for ref item in unit.diagnostics().items where item.severity == .Error and item.start >= start and item.start <= end
    {
        return true
    }

    return false
}
