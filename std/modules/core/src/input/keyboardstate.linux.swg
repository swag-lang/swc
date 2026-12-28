#global if #os == Swag.TargetOs.Linux
#global namespace Input
#global #[Swag.StrictSafety]

// Stores the X11 snapshot embedded by KeyboardState; use Keyboard for portable queries.
//
// The core X11 protocol provides the first three mouse buttons only. Extra mouse buttons
// are reported released. Keyboard, mapping and pointer requests are separate snapshots.
public struct KeyboardStateNative
{
    internal
    {
        nativePressed: [Key]bool
        nativeRunes:   [Key]rune
    }
}

private func keysymRune(symbol: u32)->rune
{
    if (symbol >= 0x20 and symbol <= 0x7E) or (symbol >= 0xA0 and symbol <= 0xFF)
    {
        return cast(rune, symbol)
    }

    if symbol >= 0x01000100 and symbol <= 0x0110FFFF
    {
        let code = symbol - 0x01000000
        if code < 0xD800 or code > 0xDFFF
        {
            return cast(rune, code)
        }
    }

    if symbol >= 0xFFB0 and symbol <= 0xFFB9
    {
        return cast(rune, symbol - 0xFFB0 + '0')
    }

    switch symbol
    {
    case 0xFF80: return ' '
    case 0xFFBD: return '='
    case 0xFFAA: return '*'
    case 0xFFAB: return '+'
    case 0xFFAC: return ','
    case 0xFFAD: return '-'
    case 0xFFAE: return '.'
    case 0xFFAF: return '/'
    default:     return 0_rune
    }
}

// Returns the modifier bit that NumLock is bound to, or zero.
//
// It can be bound to any modifier slot, so the current mapping of the server is what tells.
private func numLockModifier(context: *LinuxDesktop.Context, setup: Linux.xcb_setup_t, symbols: [..] const u32, columns: u8)->u16
{
    let connection = unwrap context.connection
    var modifiers: maybe *Linux.xcb_get_modifier_mapping_reply_t
    #[Swag.Trusted("The display is open while the program runs, and the library reads only what the request says")]
    {
        modifiers = context.xcb_get_modifier_mapping_reply(connection, context.xcb_get_modifier_mapping(connection), null)
    }

    if not modifiers
    {
        return 0
    }

    defer
    {
        #[Swag.Trusted("The server library gave this reply, and nothing uses it after this scope")]
        {
            Linux.free(modifiers)
        }
    }

    let count  = cast(u32, modifiers.keycodes_per_modifier) * 8
    let length = context.xcb_get_modifier_mapping_keycodes_length(modifiers)
    if length < 0 or cast(u32, length) < count
    {
        return 0
    }

    var codes: [..] const u8
    #[Swag.Trusted("The library says that the reply has 'length' codes, and nothing uses them after it")]
    {
        codes = Swag.makeSlice(context.xcb_get_modifier_mapping_keycodes(modifiers), length)
    }

    var result: u16
    for index in count
    {
        let code = codes[index]
        if code < setup.min_keycode or code > setup.max_keycode
        {
            continue
        }

        let offset = cast(u32, code - setup.min_keycode) * columns
        for column in cast(u32, columns) where symbols[offset + column] == 0xFF7F
        {
            result |= cast(u16, 1 << (index / modifiers.keycodes_per_modifier))
        }
    }

    return result
}

impl KeyboardStateNative
{
    internal mtd updateNative()
    {
        Slice.clear(.nativePressed)
        Slice.clear(.nativeRunes)
        let context    = catch LinuxDesktop.ensure()
        {
            return
        }
        let connection = unwrap context.connection
        var setup: *const Linux.xcb_setup_t
        #[Swag.Trusted("The display is open while the program runs, and the library reads only what the request says")]
        {
            setup = context.xcb_get_setup(connection)
        }

        let count = cast(u32, setup.max_keycode) - setup.min_keycode + 1
        if count > 255
        {
            return
        }

        var keys: maybe *Linux.xcb_query_keymap_reply_t
        #[Swag.Trusted("The display is open while the program runs, and the library reads only what the request says")]
        {
            keys = context.xcb_query_keymap_reply(connection, context.xcb_query_keymap(connection), null)
        }

        if not keys
        {
            return
        }

        defer
        {
            #[Swag.Trusted("The server library gave this reply, and nothing uses it after this scope")]
            {
                Linux.free(keys)
            }
        }

        var mapping: maybe *Linux.xcb_get_keyboard_mapping_reply_t
        #[Swag.Trusted("The display is open while the program runs, and the library reads only what the request says")]
        {
            mapping = context.xcb_get_keyboard_mapping_reply(connection,
                                                             context.xcb_get_keyboard_mapping(connection, setup.min_keycode, cast(u8, count)),
                                                             null)
        }

        if not mapping
        {
            return
        }

        defer
        {
            #[Swag.Trusted("The server library gave this reply, and nothing uses it after this scope")]
            {
                Linux.free(mapping)
            }
        }

        let columns = mapping.keysyms_per_keycode
        let length  = context.xcb_get_keyboard_mapping_keysyms_length(mapping)
        if columns == 0 or length < 0 or cast(u32, length) < count * columns
        {
            return
        }

        var symbols: [..] const u32
        #[Swag.Trusted("The library says that the reply has 'length' symbols, and nothing uses them after it")]
        {
            symbols = Swag.makeSlice(context.xcb_get_keyboard_mapping_keysyms(mapping), length)
        }

        var mask:    u16
        var pointer: maybe *Linux.xcb_query_pointer_reply_t
        #[Swag.Trusted("The display is open while the program runs, and the library reads only what the request says")]
        {
            pointer = context.xcb_query_pointer_reply(connection, context.xcb_query_pointer(connection, context.screen.root), null)
        }

        if pointer
        {
            mask = pointer.mask
            #[Swag.Trusted("The server library gave this reply, and nothing uses it after this")]
            {
                Linux.free(pointer)
            }
        }

        let numLockMask = numLockModifier(context, deref setup, symbols, columns)
        let shift       = (mask & Linux.XCB_MOD_MASK_SHIFT) != 0
        let capsLock    = (mask & Linux.XCB_MOD_MASK_LOCK) != 0
        let numLock     = (mask & numLockMask) != 0
        for key in Key
        {
            let wanted = Keyboard.keyToVirtualKey(key)
            if wanted == 0
            {
                continue
            }

            for index in 0 until count
            {
                let offset  = index * columns
                let base    = symbols[offset]
                let shifted = columns > 1 ? symbols[offset + 1] : 0_u32
                var symbol  = shift and shifted != 0 ? shifted : base
                if base >= 0xFF80 and base <= 0xFFBD
                {
                    symbol = numLock and not shift and shifted != 0 ? shifted : base
                    if Keyboard.virtualKeyToKey(symbol) != Keyboard.virtualKeyToKey(wanted)
                    {
                        continue
                    }
                }
                else if base != wanted
                {
                    continue
                }

                let code = index + setup.min_keycode
                if (keys.keys[code / 8] & (1 << (code % 8))) != 0
                {
                    .nativePressed[key] = true
                }

                if base >= 'a' and base <= 'z'
                {
                    symbol = shift != capsLock ? base - 'a' + 'A' : base
                }

                .nativeRunes[key] = keysymRune(symbol)
            }
        }

        .nativePressed[.Shift]    = .nativePressed[.LShift] or .nativePressed[.RShift]
        .nativePressed[.Control]  = .nativePressed[.LControl] or .nativePressed[.RControl]
        .nativePressed[.MenuCtrl] = .nativePressed[.LMenu] or .nativePressed[.RMenu]
        .nativePressed[.LButton]  = (mask & Linux.XCB_BUTTON_MASK_1) != 0
        .nativePressed[.MButton]  = (mask & Linux.XCB_BUTTON_MASK_2) != 0
        .nativePressed[.RButton]  = (mask & Linux.XCB_BUTTON_MASK_3) != 0
    }

    internal mtd isKeyPressed(key: Key)->bool => .nativePressed[key]
}
