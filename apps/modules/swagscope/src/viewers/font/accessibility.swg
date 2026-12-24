#global internal
#global namespace Viewers.Typeface

using Core, Gui

private const FontMapNode = Accessibility.NodeId{.Grid, 0}

private impl DocumentView
{
    // The low word is the Unicode scalar. The high word invalidates requests from a retired face.
    mtd const characterNodeId(character: rune)->Accessibility.NodeId
    {
        return {.Cell, Math.make64(.faceRevision, cast(u32, character))}
    }

    mtd accessibleCharacter(character: rune, code: string, bounds: Math.Rectangle)->Accessibility.Node
    {
        var result = Accessibility.Node{id: .characterNodeId(character), parent: FontMapNode, name: code, bounds}
        var glyph: String
        glyph.append(character)
        let face = unwrap .face
        if let name = face.glyphName(face.glyphIndex(character))
        {
            glyph += Format.toString(" · %", name)
        }

        result.value = #move glyph
        if .isEnabled()
        {
            result.actions = .Focus
        }

        if result.bounds.isEmpty()
        {
            result.state |= .Offscreen
        }

        if .shown == character
        {
            result.state |= .Selected
            if .hasFocus()
            {
                result.state |= .Focused
            }

            if .isEnabled()
            {
                result.actions |= .Copy
            }
        }

        return result
    }
}

impl Accessibility.ISource for DocumentView
{
    mtd impl snapshot()->Array!{Accessibility.Node}
    {
        var result: #returntype
        let face = .face
        if not face
        {
            return result
        }

        var root = Accessibility.Node{id: FontMapNode, parent: FontMapNode, name: texts().ui_CharacterMap,
                                      bounds: .localToSurface(.clientRect()), value: face.familyName}
        if not face.styleName.isEmpty()
        {
            root.value += Format.toString(" · %", face.styleName)
        }

        if .isEnabled()
        {
            root.actions = .Focus
            if .shown
            {
                root.actions |= .Copy
            }
        }

        if .hasFocus() and not .shown
        {
            root.state = .Focused
        }

        result.add(#move root)
        let clip = .clientRect()
        var markedVisible = false
        for ref cell, index in .cells
        {
            var position = .cellDocumentBounds(index)
            position.x -= .scrollPos.x
            position.y -= .scrollPos.y
            let local = Math.Rectangle.intersect(clip, position)
            if not local.isEmpty()
            {
                result.add(.accessibleCharacter(cell.character, cell.code, .localToSurface(local)))
                markedVisible = markedVisible or cell.character == .shown
            }
        }

        if .shown >= 0x20 and .hasFocus() and not markedVisible and face.hasChar(.shown)
        {
            let code = Format.toString("U+%{X04}", cast(u32, .shown))
            result.add(.accessibleCharacter(.shown, code, {}))
        }

        return result
    }

    mtd impl perform(id: Accessibility.NodeId, action: Accessibility.Action)->bool
    {
        if .isPendingDestroy or not .isVisible() or not .isEnabled()
        {
            return false
        }

        if id == FontMapNode
        {
            switch action
            {
            case .Focus:
                .setFocus()
                return true

            case .Copy:
                return .copyMarkedCharacter()

            default:
                return false
            }
        }

        if id.role != .Cell or (id.address >> 32) != .faceRevision
        {
            return false
        }

        let character = cast(rune, cast #wrap (u32, id.address))
        if character < 0x20 or
           not Utf8.isValidRune(character) or
           not (.face?.hasChar(character) orelse false)
        {
            return false
        }

        switch action
        {
        case .Focus:
            .setFocus()
            .showCharacter(character)
            return .shown == character

        case .Copy where .shown == character:
            return .copyMarkedCharacter()

        default:
            return false
        }
    }
}
