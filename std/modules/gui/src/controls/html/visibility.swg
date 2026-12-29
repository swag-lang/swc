#global #[Swag.StrictSafety]
#global internal

using Core

enum HtmlVisibility
{
    Invalid
    Inherit
    Visible
    Hidden
}

struct HtmlHoverVisibilityRule
{
    rule:  u32
    value: HtmlVisibility
}

struct HtmlHoverVisibility
{
    element:  u32
    parent:   u32
    first:    u32
    count:    u32
    base:     HtmlVisibility
    fallback: bool
}

impl HtmlStyleResolver
{
    private mtd const visibilityValue(declaration: *const HtmlDeclaration)->HtmlVisibility
    {
        let source = declaration.value.toString()
        let value  = Utf8.contains(source, "var(") ? .resolveVariables(source) : String.from(source)
        switch value.toLower().toString()
        {
        case "hidden", "collapse": return .Hidden
        case "visible", "initial": return .Visible
        case "inherit", "unset":   return .Inherit
        default: return .Invalid
        }
    }

    // Keeps the normal computed visibility for geometry. Hover declarations that could beat
    // that value are resolved only when a visible area's paint or hit test needs them.
    mtd applyVisibility(style: *HtmlComputedStyle, element: u32, inlineBlock: maybe *const HtmlDeclarationBlock)
        where ends any HtmlValuePool.hoverVisibility
        where ends any HtmlValuePool.hoverVisibilityRules
    {
        var base   = HtmlVisibility.Inherit
        var weight = 0_u64
        for entry in .entries where entry.hoverRule == HtmlNoNode
        {
            let declaration = ref .sheet.blocks[entry.block].declarations[entry.declaration]
            if declaration.property == .Visibility
            {
                let value = .visibilityValue(declaration)
                if value != .Invalid
                {
                    base   = value
                    weight = entry.key
                }
            }
        }

        if inlineBlock
        {
            for declaration, index in inlineBlock.declarations where declaration.property == .Visibility
            {
                let key   = HtmlStyleResolver.cascadeKey(declaration.important, 0x7FFFFF, 0xFFFFFFF, cast(u32, index))
                let value = .visibilityValue(declaration)
                if key >= weight and value != .Invalid
                {
                    base   = value
                    weight = key
                }
            }
        }

        let parent    = style.hoverVisibility
        let inherited = style.visible
        if base != .Inherit
        {
            style.visible         = base == .Visible
            style.hoverVisibility = HtmlNoNode
        }

        if not .sheet.hasHoverVisibility
        {
            return
        }

        let first = cast(u32, .pool.hoverVisibilityRules.count)
        for index in .entries.count
        {
            let entry = ref .entries[.entries.count - 1 - index]
            if entry.key <= weight
            {
                break
            }

            if entry.hoverRule != HtmlNoNode
            {
                let declaration = ref .sheet.blocks[entry.block].declarations[entry.declaration]
                let value       = .visibilityValue(declaration)
                if value != .Invalid
                {
                    .pool.hoverVisibilityRules.add(HtmlHoverVisibilityRule{entry.hoverRule, value})
                }
            }
        }

        let count = cast(u32, .pool.hoverVisibilityRules.count) - first
        if count
        {
            style.hoverVisibility = cast(u32, .pool.hoverVisibility.count)
            .pool.hoverVisibility.add(HtmlHoverVisibility{element, parent, first, count, base, inherited})
        }
    }
}

impl HtmlPainter
{
    mtd const styleVisible(style: *const HtmlComputedStyle)->bool
    {
        let attached = .hoverStyle
        if style.hoverVisibility == HtmlNoNode or
           not attached or
           attached.match.hoverNode == HtmlNoNode
        {
            return style.visible
        }

        let resolver: *const HtmlStyleResolver = attached
        let pool  = resolver.pool
        var index = style.hoverVisibility
        while index != HtmlNoNode
        {
            let entry = ref pool.hoverVisibility[index]
            var value = entry.base
            for offset in entry.count
            {
                let candidate = ref pool.hoverVisibilityRules[entry.first + offset]
                if resolver.sheet.matches(ref resolver.sheet.rules[candidate.rule], entry.element, ref resolver.match)
                {
                    value = candidate.value
                    break
                }
            }

            if value != .Inherit
            {
                return value == .Visible
            }

            if entry.parent == HtmlNoNode
            {
                return entry.fallback
            }

            index = entry.parent
        }

        return style.visible
    }
}
