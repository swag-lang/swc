#global if WINDOWS
#global namespace Input
#global #[Swag.StrictSafety]

using Swag, Win32

// Gives the two codes of a key from each other. A code that several keys share gives the last one of the list.
internal struct KeyTables
{
    toVirtual: [Key] u8
    toKey:     [256] u8
}

private impl KeyTables
{
    mtd set(key: Key, vkey: u8)
    {
        .toVirtual[key] = vkey
        .toKey[vkey]    = cast(u8, key)
    }
}

impl Keyboard
{
    internal const Tables: KeyTables = #run
    {
        var tables: KeyTables
        tables.set(.A, 'A')
        tables.set(.Add, cast(u8, VK_ADD))
        tables.set(.Apps, cast(u8, VK_APPS))
        tables.set(.Attn, cast(u8, VK_ATTN))
        tables.set(.B, 'B')
        tables.set(.Back, cast(u8, VK_BACK))
        tables.set(.BrowserBack, cast(u8, VK_BROWSER_BACK))
        tables.set(.BrowserFavorites, cast(u8, VK_BROWSER_FAVORITES))
        tables.set(.BrowserForward, cast(u8, VK_BROWSER_FORWARD))
        tables.set(.BrowserHome, cast(u8, VK_BROWSER_HOME))
        tables.set(.BrowserRefresh, cast(u8, VK_BROWSER_REFRESH))
        tables.set(.BrowserSearch, cast(u8, VK_BROWSER_SEARCH))
        tables.set(.BrowserStop, cast(u8, VK_BROWSER_STOP))
        tables.set(.C, 'C')
        tables.set(.Cancel, cast(u8, VK_CANCEL))
        tables.set(.Capital, cast(u8, VK_CAPITAL))
        tables.set(.CapsLock, cast(u8, VK_CAPITAL))
        tables.set(.Clear, cast(u8, VK_CLEAR))
        tables.set(.Control, cast(u8, VK_CONTROL))
        tables.set(.Crsel, cast(u8, VK_CRSEL))
        tables.set(.D, 'D')
        tables.set(.D0, '0')
        tables.set(.D1, '1')
        tables.set(.D2, '2')
        tables.set(.D3, '3')
        tables.set(.D4, '4')
        tables.set(.D5, '5')
        tables.set(.D6, '6')
        tables.set(.D7, '7')
        tables.set(.D8, '8')
        tables.set(.D9, '9')
        tables.set(.Decimal, cast(u8, VK_DECIMAL))
        tables.set(.Delete, cast(u8, VK_DELETE))
        tables.set(.Divide, cast(u8, VK_DIVIDE))
        tables.set(.Down, cast(u8, VK_DOWN))
        tables.set(.E, 'E')
        tables.set(.End, cast(u8, VK_END))
        tables.set(.Enter, cast(u8, VK_RETURN))
        tables.set(.EraseEof, cast(u8, VK_EREOF))
        tables.set(.Escape, cast(u8, VK_ESCAPE))
        tables.set(.Execute, cast(u8, VK_EXECUTE))
        tables.set(.Exsel, cast(u8, VK_EXSEL))
        tables.set(.F, 'F')
        tables.set(.F1, cast(u8, VK_F1))
        tables.set(.F10, cast(u8, VK_F10))
        tables.set(.F11, cast(u8, VK_F11))
        tables.set(.F12, cast(u8, VK_F12))
        tables.set(.F13, cast(u8, VK_F13))
        tables.set(.F14, cast(u8, VK_F14))
        tables.set(.F15, cast(u8, VK_F15))
        tables.set(.F16, cast(u8, VK_F16))
        tables.set(.F17, cast(u8, VK_F17))
        tables.set(.F18, cast(u8, VK_F18))
        tables.set(.F19, cast(u8, VK_F19))
        tables.set(.F2, cast(u8, VK_F2))
        tables.set(.F20, cast(u8, VK_F20))
        tables.set(.F21, cast(u8, VK_F21))
        tables.set(.F22, cast(u8, VK_F22))
        tables.set(.F23, cast(u8, VK_F23))
        tables.set(.F24, cast(u8, VK_F24))
        tables.set(.F3, cast(u8, VK_F3))
        tables.set(.F4, cast(u8, VK_F4))
        tables.set(.F5, cast(u8, VK_F5))
        tables.set(.F6, cast(u8, VK_F6))
        tables.set(.F7, cast(u8, VK_F7))
        tables.set(.F8, cast(u8, VK_F8))
        tables.set(.F9, cast(u8, VK_F9))
        tables.set(.FinalMode, cast(u8, VK_FINAL))
        tables.set(.G, 'G')
        tables.set(.H, 'H')
        tables.set(.HangulMode, cast(u8, VK_HANGEUL))
        tables.set(.HanjaMode, cast(u8, VK_HANJA))
        tables.set(.Help, cast(u8, VK_HELP))
        tables.set(.Home, cast(u8, VK_HOME))
        tables.set(.I, 'I')
        tables.set(.ImeAccept, cast(u8, VK_ACCEPT))
        tables.set(.ImeConvert, cast(u8, VK_CONVERT))
        tables.set(.ImeModeChange, cast(u8, VK_MODECHANGE))
        tables.set(.ImeNonConvert, cast(u8, VK_NONCONVERT))
        tables.set(.Insert, cast(u8, VK_INSERT))
        tables.set(.J, 'J')
        tables.set(.JunjaMode, cast(u8, VK_JUNJA))
        tables.set(.K, 'K')
        tables.set(.KanaMode, cast(u8, VK_KANA))
        tables.set(.KanjiMode, cast(u8, VK_KANJI))
        tables.set(.L, 'L')
        tables.set(.LButton, cast(u8, VK_LBUTTON))
        tables.set(.LControl, cast(u8, VK_LCONTROL))
        tables.set(.LMenu, cast(u8, VK_LMENU))
        tables.set(.LShift, cast(u8, VK_LSHIFT))
        tables.set(.LWin, cast(u8, VK_LWIN))
        tables.set(.LaunchApplication1, cast(u8, VK_LAUNCH_APP1))
        tables.set(.LaunchApplication2, cast(u8, VK_LAUNCH_APP2))
        tables.set(.LaunchMail, cast(u8, VK_LAUNCH_MAIL))
        tables.set(.Left, cast(u8, VK_LEFT))
        tables.set(.LineFeed, cast(u8, 0x0A))
        tables.set(.M, 'M')
        tables.set(.MButton, cast(u8, VK_MBUTTON))
        tables.set(.MediaNextTrack, cast(u8, VK_MEDIA_NEXT_TRACK))
        tables.set(.MediaPlayPause, cast(u8, VK_MEDIA_PLAY_PAUSE))
        tables.set(.MediaPreviousTrack, cast(u8, VK_MEDIA_PREV_TRACK))
        tables.set(.MediaStop, cast(u8, VK_MEDIA_STOP))
        tables.set(.MenuCtrl, cast(u8, VK_MENU))
        tables.set(.Multiply, cast(u8, VK_MULTIPLY))
        tables.set(.N, 'N')
        tables.set(.Next, cast(u8, VK_NEXT))
        tables.set(.NoName, cast(u8, VK_NONAME))
        tables.set(.NumLock, cast(u8, VK_NUMLOCK))
        tables.set(.NumPad0, cast(u8, VK_NUMPAD0))
        tables.set(.NumPad1, cast(u8, VK_NUMPAD1))
        tables.set(.NumPad2, cast(u8, VK_NUMPAD2))
        tables.set(.NumPad3, cast(u8, VK_NUMPAD3))
        tables.set(.NumPad4, cast(u8, VK_NUMPAD4))
        tables.set(.NumPad5, cast(u8, VK_NUMPAD5))
        tables.set(.NumPad6, cast(u8, VK_NUMPAD6))
        tables.set(.NumPad7, cast(u8, VK_NUMPAD7))
        tables.set(.NumPad8, cast(u8, VK_NUMPAD8))
        tables.set(.NumPad9, cast(u8, VK_NUMPAD9))
        tables.set(.O, 'O')
        tables.set(.Oem1, cast(u8, VK_OEM_1))
        tables.set(.Oem102, cast(u8, VK_OEM_102))
        tables.set(.Oem2, cast(u8, VK_OEM_2))
        tables.set(.Oem3, cast(u8, VK_OEM_3))
        tables.set(.Oem4, cast(u8, VK_OEM_4))
        tables.set(.Oem5, cast(u8, VK_OEM_5))
        tables.set(.Oem6, cast(u8, VK_OEM_6))
        tables.set(.Oem7, cast(u8, VK_OEM_7))
        tables.set(.Oem8, cast(u8, VK_OEM_8))
        tables.set(.OemBackslash, cast(u8, VK_OEM_102))
        tables.set(.OemClear, cast(u8, VK_OEM_CLEAR))
        tables.set(.OemCloseBrackets, cast(u8, VK_OEM_6))
        tables.set(.OemMinus, cast(u8, VK_OEM_MINUS))
        tables.set(.OemOpenBrackets, cast(u8, VK_OEM_4))
        tables.set(.OemPeriod, cast(u8, VK_OEM_PERIOD))
        tables.set(.OemPipe, cast(u8, VK_OEM_5))
        tables.set(.OemQuestion, cast(u8, VK_OEM_2))
        tables.set(.OemQuotes, cast(u8, VK_OEM_7))
        tables.set(.OemSemicolon, cast(u8, VK_OEM_1))
        tables.set(.OemComma, cast(u8, VK_OEM_COMMA))
        tables.set(.OemPlus, cast(u8, VK_OEM_PLUS))
        tables.set(.OemTilde, cast(u8, VK_OEM_3))
        tables.set(.P, 'P')
        tables.set(.Pa1, cast(u8, VK_PA1))
        tables.set(.Packet, cast(u8, VK_PACKET))
        tables.set(.PageDown, cast(u8, VK_NEXT))
        tables.set(.PageUp, cast(u8, VK_PRIOR))
        tables.set(.Pause, cast(u8, VK_PAUSE))
        tables.set(.Play, cast(u8, VK_PLAY))
        tables.set(.Print, cast(u8, VK_PRINT))
        tables.set(.PrintScreen, cast(u8, VK_SNAPSHOT))
        tables.set(.Prior, cast(u8, VK_PRIOR))
        tables.set(.Process, cast(u8, VK_PROCESSKEY))
        tables.set(.Q, 'Q')
        tables.set(.R, 'R')
        tables.set(.RButton, cast(u8, VK_RBUTTON))
        tables.set(.RControl, cast(u8, VK_RCONTROL))
        tables.set(.RMenu, cast(u8, VK_RMENU))
        tables.set(.RShift, cast(u8, VK_RSHIFT))
        tables.set(.RWin, cast(u8, VK_RWIN))
        tables.set(.Return, cast(u8, VK_RETURN))
        tables.set(.Right, cast(u8, VK_RIGHT))
        tables.set(.S, 'S')
        tables.set(.Scroll, cast(u8, VK_SCROLL))
        tables.set(.Select, cast(u8, VK_SELECT))
        tables.set(.SelectMedia, cast(u8, VK_LAUNCH_MEDIA_SELECT))
        tables.set(.Separator, cast(u8, VK_SEPARATOR))
        tables.set(.Shift, cast(u8, VK_SHIFT))
        tables.set(.Sleep, cast(u8, VK_SLEEP))
        tables.set(.Space, cast(u8, VK_SPACE))
        tables.set(.Subtract, cast(u8, VK_SUBTRACT))
        tables.set(.T, 'T')
        tables.set(.Tab, cast(u8, VK_TAB))
        tables.set(.U, 'U')
        tables.set(.Up, cast(u8, VK_UP))
        tables.set(.V, 'V')
        tables.set(.VolumeDown, cast(u8, VK_VOLUME_DOWN))
        tables.set(.VolumeMute, cast(u8, VK_VOLUME_MUTE))
        tables.set(.VolumeUp, cast(u8, VK_VOLUME_UP))
        tables.set(.W, 'W')
        tables.set(.X, 'X')
        tables.set(.XButton1, cast(u8, VK_XBUTTON1))
        tables.set(.XButton2, cast(u8, VK_XBUTTON2))
        tables.set(.Y, 'Y')
        tables.set(.Z, 'Z')
        tables.set(.Zoom, cast(u8, VK_ZOOM))
        return tables
    }

    // Returns the Windows virtual-key code of `key`, or zero when it has none.
    public func keyToVirtualKey(key: Key)->VirtualKey => cast(VirtualKey, Tables.toVirtual[key])

    // Returns the key of the Windows virtual-key code `vkey`, or `Key.None` when it has none.
    public func virtualKeyToKey(vkey: VirtualKey)->Key
    {
        if vkey > 255
        {
            return Key.None
        }

        for key in Key where cast(u8, key) == Tables.toKey[vkey]
        {
            return key
        }

        return Key.None
    }
}

public impl Keyboard
{
    // Returns whether `key` is down right now, according to the operating system.
    func isKeyPressed(key: Key)->bool
    {
        let vkey = Tables.toVirtual[key]
        if vkey == 0
        {
            return false
        }

        #[Swag.Trusted("The call takes and gives one number")]
        {
            return GetAsyncKeyState(cast(s32, vkey)) < 0
        }
    }

    // Returns the character `key` produces with the modifiers of the latest state, or zero when it produces none or several.
    mtd keyToRune(key: Key)->rune
    {
        let virt = keyToVirtualKey(key)
        var uc:  [5] WCHAR
        var res: s32
        #[Swag.Trusted("The system reads the 256 bytes of the state and writes at most 4 units")]
        {
            res = ToUnicode(virt, MapVirtualKeyW(virt, MAPVK_VK_TO_VSC), .currentState.nativeState, uc, 4, 0)
        }

        if res == 1
        {
            return cast(rune, uc[0])
        }

        return 0_rune
    }
}
