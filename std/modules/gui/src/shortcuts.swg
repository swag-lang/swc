using Core, Swag

// A missing record uses the registered bindings. A record with no key disables them.
internal struct ShortcutOverride
{
    command:   String
    modifiers: Input.KeyModifiers
    key:       Input.Key
    source:    bool
}

internal func shortcutOverride(bindings: [..] const ShortcutOverride, id: WndId)->maybe *const ShortcutOverride
    where result from bindings
{
    for ref binding in bindings where binding.command == id
    {
        return binding
    }

    return null
}

internal func setShortcutOverride(bindings: *Array!{ShortcutOverride}, id: WndId, modifiers: Input.KeyModifiers, key: Input.Key, source = false)
    where ends bindings
{
    for ref binding in deref bindings where binding.command == id
    {
        binding.modifiers = modifiers
        binding.key       = key
        binding.source    = source
        return
    }

    bindings.add({command: id, modifiers: modifiers, key: key, source: source})
}

internal func resetShortcutOverride(bindings: *Array!{ShortcutOverride}, id: WndId)
    where ends bindings
{
    for binding, index in deref bindings where binding.command == id
    {
        bindings.removeAtOrdered(index)
        return
    }
}

internal func sameChord(a, b: KeyShortcut)->bool => a.key == b.key and a.modifiers == b.modifiers

internal func hasShortcutChord(shortcuts: [..] const KeyShortcut, shortcut: KeyShortcut)->bool
{
    for existing in shortcuts where sameChord(existing, shortcut)
    {
        return true
    }

    return false
}

internal func effectiveShortcuts(defaults: [..] const KeyShortcut, bindings: [..] const ShortcutOverride, result: *Array!{KeyShortcut})
    where ends result
{
    for shortcut in defaults where not shortcutOverride(bindings, shortcut.id)
    {
        result.add(shortcut)
    }

    for ref binding in bindings where binding.key != .None
    {
        for shortcut in defaults where shortcut.id == binding.command
        {
            result.add({binding.modifiers, binding.key, shortcut.id, shortcut.target})
            break
        }
    }
}

public impl Application
{
    // Registers a default system-wide shortcut that can be changed from Keyboard Shortcuts.
    //
    // Register these once per command and target. Multiple defaults may route to the same
    // command. A saved binding replaces all its defaults, and an explicitly cleared binding
    // registers nothing. A native registration failure leaves the default in the options.
    mtd registerUserHotKey(modifiers: Input.KeyModifiers, key: Input.Key, id: WndId, target: *Wnd) fail
        where .hotKeys keeps id
        where .hotKeys keeps target
        where ends .defaultUserHotKeys
        where ends .hotKeys
    {
        let configured        = shortcutOverride(.shortcutOverrides.toSlice(), id)
        var alreadyRegistered = false
        for shortcut in .defaultUserHotKeys where shortcut.id == id and shortcut.target == target
        {
            if shortcut.modifiers == modifiers and shortcut.key == key
            {
                return
            }

            alreadyRegistered = true
        }

        .defaultUserHotKeys.add({modifiers, key, id, target})
        var chord = KeyShortcut{modifiers, key, id, target}
        if configured
        {
            if alreadyRegistered or configured.key == .None
            {
                return
            }

            chord.modifiers = configured.modifiers
            chord.key       = configured.key
        }

        for current in .hotKeys where sameChord(chord, current)
        {
            if current.id == id and current.target == target
            {
                return
            }

            fail shortcutUnavailable(chord)
        }

        try .registerHotKey(chord.modifiers, chord.key, id, target)
    }

    // Lists the configured system-wide shortcuts that the application could not register.
    mtd unavailableUserHotKeys()->Array!{String}
    {
        var wanted: Array!{KeyShortcut}
        effectiveShortcuts(.defaultUserHotKeys.toSlice(), .shortcutOverrides.toSlice(), ref wanted)
        var result: #returntype
        for shortcut in wanted
        {
            let active = .hotKeyShortcut(shortcut.modifiers, shortcut.key)
            if active.id != shortcut.id or active.wnd != shortcut.target
            {
                result.add(Input.formatKeyShortcut(shortcut.modifiers, shortcut.key))
            }
        }

        return result
    }

    internal mtd notifyShortcutsChanged()
    {
        for surface in .surfaces where surface.wnd.view != null
        {
            surface.wnd.view.notifyEvent(.ShortcutsChanged)
            surface.wnd.view.invalidate()
        }
    }

    internal mtd isUserHotKey(id: WndId)->bool
    {
        for shortcut in .defaultUserHotKeys where shortcut.id == id
        {
            return true
        }

        return false
    }

    internal mtd retireUserHotKeys(wnd: *Wnd)
    {
        for index in reversed(.defaultUserHotKeys.count) where .defaultUserHotKeys[index].target == wnd
        {
            .defaultUserHotKeys.removeAtOrdered(index)
        }
    }

    internal mtd restoreShortcuts(bindings: Array!{ShortcutOverride})
    {
        catch .updateShortcuts(bindings, persist: false)
    }

    internal mtd routeCustomizedShortcut(target: *Wnd, key: *const KeyEvent)->bool
    {
        if .shortcutOverrides.isEmpty() or target is EditBox
        {
            return false
        }

        let overrides = .shortcutOverrides.toSlice()
        var hasSources, matchesLocal: bool
        for ref binding in overrides
        {
            if binding.source
            {
                hasSources = true
            }
            else if binding.key == key.key and
                    binding.modifiers == key.modifiers and
                    not .isUserHotKey(binding.command)
            {
                matchesLocal = true
            }
        }

        var replacesDefault: bool
        var lens: maybe *Lens.View
        var node: maybe *Wnd = target
        while node
        {
            if hasSources and not lens and node.shortcutLens and not node.shortcutLens.isPendingDestroy
            {
                lens = node.shortcutLens
            }

            for chord in node.keyShortcuts where chord.key == key.key and chord.modifiers == key.modifiers
            {
                if shortcutOverride(overrides, chord.id)
                {
                    replacesDefault = true
                }
            }

            node = node.ownerOrParent()
        }

        if lens and lens.routeSourceShortcut(target, key)
        {
            return true
        }

        if matchesLocal or replacesDefault
        {
            if let id = target.keyShortcut(key.modifiers, key.key)
            {
                target.sendCommandEvent(id)
                return true
            }
        }

        return replacesDefault
    }

    // Keep existing claims until new chords and the preference file have both succeeded.
    internal mtd updateShortcuts(bindings: Array!{ShortcutOverride}, persist = true) fail
    {
        var previous, wanted: Array!{KeyShortcut}
        effectiveShortcuts(.defaultUserHotKeys.toSlice(), .shortcutOverrides.toSlice(), ref previous)
        effectiveShortcuts(.defaultUserHotKeys.toSlice(), bindings.toSlice(), ref wanted)

        var active, claimed: Array!{KeyShortcut}
        var committed = false
        defer
        {
            if not committed
            {
                for shortcut in claimed
                {
                    unregisterNativeHotKey(shortcut.modifiers, shortcut.key)
                }
            }
        }

        for shortcut in .hotKeys where not .isUserHotKey(shortcut.id)
        {
            active.add(shortcut)
        }

        for shortcut in wanted
        {
            if hasShortcutChord(active.toSlice(), shortcut)
            {
                if persist
                {
                    fail shortcutUnavailable(shortcut)
                }

                continue
            }

            if not .hotKeysDisabled and not hasShortcutChord(.hotKeys.toSlice(), shortcut)
            {
                catch registerNativeHotKey(shortcut.modifiers, shortcut.key)
                {
                    // An existing unavailable chord does not block an unrelated edit.
                    if persist and not hasShortcutChord(previous.toSlice(), shortcut)
                    {
                        fail shortcutUnavailable(shortcut)
                    }

                    continue
                }

                claimed.add(shortcut)
            }

            active.add(shortcut)
        }

        let old = .shortcutOverrides
        .shortcutOverrides = bindings
        if persist
        {
            catch .saveState() as e
            {
                .shortcutOverrides = old
                fail e
            }
        }

        if not .hotKeysDisabled
        {
            for shortcut in .hotKeys where not hasShortcutChord(active.toSlice(), shortcut)
            {
                unregisterNativeHotKey(shortcut.modifiers, shortcut.key)
            }
        }

        .hotKeys  = #move active
        committed = true
        .notifyShortcutsChanged()
    }
}

private func shortcutUnavailable(chord: KeyShortcut)->Errors.InvalidFormatError
{
    let name = Input.formatKeyShortcut(chord.modifiers, chord.key)
    return {Errors.mkString(Format.toString(strings().shortcuts_Unavailable, name).toString())}
}
