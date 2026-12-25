#global internal
#global namespace Semantic

using Core

// Holds a part of a source that `Swag.Trusted` covers.
private struct TrustedRange
{
    unit:  u32
    first: u32     // Offset of its first byte
    last:  u32     // Offset after the last one
}

// Holds the code that somebody read instead of the compiler.
struct TrustedCode
{
    private ranges: Array!{TrustedRange}
}

impl TrustedCode
{
    // Finds the trusted functions and blocks of the strict sources.
    mtd read(program: *const Program)
        where ends .ranges
    {
        for ref use in program.attributeUses where use.known != 0 and
                                                   program.units[use.unit].isStrict and
                                                   program.names.get(use.known) == "Trusted"
        {
            .ranges.add(rangeOf(program, use))
        }
    }

    // Returns whether a mistake is left to who wrote the reason: only an operation that nothing else can make.
    mtd const accepts(finding: *const StrictFinding)->bool
    {
        if finding.id != .StrictErrUntrustedOperation and finding.id != .StrictErrUnboundedWait
        {
            return false
        }

        for ref range in .ranges where range.unit == finding.unit and
                                       range.first <= finding.start and
                                       finding.start < range.last
        {
            return true
        }

        return false
    }
}

// Returns the bytes from an attribute to the end of the body that follows it: a block, or an expression after `=>`.
private func rangeOf(program: *const Program, use: *const AttributeUse)->TrustedRange
{
    let tokens = ref program.units[use.unit].syntax.tokens
    let tree   = program.treeOf(use.unit)
    let first  = tree.node(use.item).token
    var at     = first
    var nested = 0_s32
    var braces = 0_s32
    while tokens.items[at].kind != .EndOfFile
    {
        switch tokens.items[at].kind
        {
        case .SymLeftParen, .SymLeftBracket, .SymAttrStart:
            nested += 1

        case .SymRightParen, .SymRightBracket:

            // The list of attributes ends with a bracket that starts before.
            nested = Math.max(nested - 1, 0)

        case .SymEqualGreater where nested == 0 and braces == 0:
            var start, last = 0_u32
            program.extentOf(use.unit, tree.child(use.group, Slot.FunctionDecl.Body), ref start, ref last)
            return {use.unit, tokens.items[first].start, tokens.items[last].start + 1}

        case .SymLeftCurly where nested == 0 and braces == 0 and tokens.items[at - 1].kind == .SymBang:
            // The generic parameters, or those of a type, and not the body.
            var depth = 1
            while depth != 0 and tokens.items[at + 1].kind != .EndOfFile
            {
                at    += 1
                depth += tokens.items[at].kind == .SymLeftCurly ? 1 : tokens.items[at].kind == .SymRightCurly ? -1 : 0
            }

        case .SymLeftCurly where nested == 0:
            braces += 1

        case .SymRightCurly where nested == 0:
            braces -= 1
            if braces <= 0
            {
                return {use.unit, tokens.items[first].start, tokens.items[at].start + 1}
            }

        default:
            break
        }

        at += 1
    }

    return {use.unit, tokens.items[first].start, tokens.items[first].start}
}
