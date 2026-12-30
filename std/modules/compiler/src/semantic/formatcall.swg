#global internal
#global namespace Semantic

using Core

// Matches the standard library attribute at its declaration.
private func checksFormat(program: *const Program, uses: u32)->bool
{
    var item = uses
    while item != 0
    {
        let use = ref program.attributeUses[item - 1]
        item    = use.previous
        if use.symbol == 0 or program.simpleName(use.symbol) != "CheckedArguments"
        {
            continue
        }

        let attribute = ref program.symbols[use.symbol]
        let unit      = ref program.units[attribute.unit]
        if unit.module == NoModule or program.simpleName(attribute.parent) != "Format"
        {
            continue
        }

        let module = program.modules[unit.module].space
        if program.symbols[attribute.parent].parent == module and program.simpleName(module) == "Core"
        {
            return true
        }
    }

    return false
}

// Checks direct formatting calls when the text and the number of supplied arguments are known.
func checkFormatCall(body: *Body, info: *const FunctionInfo, site: *const CallSite,
                     order: [..] const u32, values: [..] const Operand, count: u64)->bool
{
    let program = body.program
    if site.target.isValue() or not checksFormat(program, info.attributes.uses)
    {
        return true
    }

    let named = info.isMethod ? 3 : 2
    if info.paramCount < named
    {
        body.report(.SemaErrFormatSignature, site.calleeNode)
        return false
    }

    let last   = info.paramCount - 1
    let format = last - 1
    let rest   = program.params[info.firstParam + last]
    let text   = program.params[info.firstParam + format]
    if not rest.isVariadic or not (body.typeOf(rest.type).flags & .Open) or text.type != Native.String
    {
        body.report(.SemaErrFormatSignature, site.calleeNode)
        return false
    }

    let value = values[format]
    if value.kind != .Data or isForwarded(site, order[last], rest)
    {
        return true
    }

    let use  = Format.checkArguments(program.textOf(value), count)
    let node = order[format] != NoValue ? site.arguments[order[format]].node : site.node
    switch use.kind
    {
    case .MalformedIndex:
        body.report(.SemaErrFormatIndex, node)
    case .MissingArgument:
        body.report(.SemaErrFormatMissingArgument, node, {"value", Format.toString("%", use.index)})
    case .UnusedArgument:
        body.report(.SemaErrFormatUnusedArgument, node, {"value", Format.toString("%", use.index)})
    case .Valid:
        return true
    }

    return false
}
