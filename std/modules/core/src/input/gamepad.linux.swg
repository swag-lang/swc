#global if #os == Swag.TargetOs.Linux
#global namespace Input
#global #[Swag.StrictSafety]

private struct EvdevDevice
{
    descriptor: s32
    number:     u32
}

internal func evdevHasBit(bits: [..] const u8, bit: u32)->bool
    where never locks
{
    return bit / 8 < bits.count and (bits[bit / 8] & (1 << (bit % 8))) != 0
}

// Reads into `destination` with `request`, which holds the greatest number of bytes that the kernel writes.
internal func evdevRead(fd: s32, request: u64, destination: [..] u8)->s32 fail
    where locks Swag
{
    var result: s32
    #[Swag.Trusted("This function checks that the slice has the count of bytes of the request")]
    {
        Swag.assert(((request >> 16) & 0x3FFF) <= destination.count)
        result = Linux.ioctl(fd, request, destination.buffer)
    }

    return cast(s32, try Errors.callLinux(null, result))
}

// Returns the number of an event file, or a negative one for another name.
private func eventNumber(name: [..] const u8)->s64
{
    if name[0] != 'e' or name[1] != 'v' or name[2] != 'e' or name[3] != 'n' or name[4] != 't'
    {
        return -1
    }

    var number = 0_s64
    var digits = 0_u32
    for position in 5_u32 until name.count
    {
        let digit = name[position]
        if digit < '0' or digit > '9'
        {
            break
        }

        number = number * 10 + cast(s64, digit - '0')
        digits += 1
        if digits > 10
        {
            return -1
        }
    }

    return not digits or number > Swag.U32.Max or name[5 + digits] ? -1 : number
}

// Shows the entries of the directory of the input devices, and closes it at its end.
#[Swag.NoCopy]
private struct DeviceDirectory
{
    opened: maybe *void
}

private impl DeviceDirectory
{
    func open()->DeviceDirectory fail
    {
        var result: #returntype
        #[Swag.Trusted("The literal ends with a zero")]
        {
            result.opened = Linux.opendir("/dev/input".buffer)
        }

        if not result.opened
        {
            try Errors.failLinuxError(Linux.errno(), "/dev/input")
        }

        return result
    }

    #[Swag.Trusted("Only 'open' gives the address, and nothing uses it after this end")]
    mtd opDrop()
    {
        if .opened
        {
            discard Linux.closedir(.opened)
        }
    }

    // Goes back to the first entry.
    #[Swag.Trusted("'open' gives the address of an open directory")]
    mtd rewind()
    {
        Linux.rewinddir(unwrap .opened)
    }

    // Gives the number of the next entry, negative when it is not an event file, and returns false at the end.
    #[Swag.Trusted("'open' gives the address of an open directory, and the entry stays in place until the next read")]
    mtd next(number: *s64)->bool
    {
        let entry = Linux.readdir(unwrap .opened)
        if not entry
        {
            return false
        }

        deref number = eventNumber(entry.d_name)
        return true
    }

    // Opens the event file `number`, and gives a negative number when it fails.
    #[Swag.Trusted("A String ends with a zero, and 'open' gives the address of an open directory")]
    mtd openEvent(number: s64, access: s32)->s32
    {
        let name = Format.toString("event%", number)
        return Linux.openat(Linux.dirfd(unwrap .opened), name.storage(), access | Linux.O_NONBLOCK | Linux.O_CLOEXEC)
    }
}

// Enumeration always uses read permission. Asking for rumble must not renumber read-only pads.
internal func openEvdevGamepad(padIndex: u32, writable: bool = false)->EvdevDevice fail
    where locks Swag
{
    var directory = try DeviceDirectory.open()
    var previous  = -1_s64
    for index in cast(u64, padIndex) + 1
    {
        var candidate = Swag.S64.Max
        var selected  = -1_s32
        defer if selected >= 0
        {
            Posix.close(selected)
        }

        directory.rewind()
        for
        {
            var number: s64
            if not directory.next(ref number)
            {
                break
            }

            if number <= previous or number >= candidate
            {
                continue
            }

            let fd = directory.openEvent(number, Linux.O_RDONLY)
            if fd < 0
            {
                continue
            }

            var keep = false
            defer if not keep
            {
                Posix.close(fd)
            }

            var keys: [96] u8
            var axes: [8] u8
            let keyResult  = catch evdevRead(fd, Linux.EVIOCGBIT(Linux.EV_KEY, keys.count), keys) { continue }
            let axisResult = catch evdevRead(fd, Linux.EVIOCGBIT(Linux.EV_ABS, axes.count), axes) { continue }
            if keyResult == 0 or
               axisResult == 0 or
               not evdevHasBit(keys, Linux.BTN_GAMEPAD) or
               not evdevHasBit(axes, Linux.ABS_X) or
               not evdevHasBit(axes, Linux.ABS_Y)
            {
                continue
            }

            if selected >= 0
            {
                Posix.close(selected)
            }

            selected  = fd
            candidate = number
            keep      = true
        }

        if selected < 0
        {
            try Errors.failLinuxError(Linux.ENODEV)
        }

        if index == padIndex
        {
            if writable
            {
                let fd = directory.openEvent(candidate, Linux.O_RDWR)
                if fd < 0
                {
                    try Errors.failLinuxError(Linux.errno())
                }

                var keep = false
                defer if not keep
                {
                    Posix.close(fd)
                }

                var original, replacement: Linux.stat
                var known: bool
                #[Swag.Trusted("The system writes one description in each")]
                {
                    known = Linux.fstat(selected, ref original) == 0 and Linux.fstat(fd, ref replacement) == 0
                }

                if not known
                {
                    try Errors.failLinuxError(Linux.errno())
                }

                if original.st_dev != replacement.st_dev or
                   original.st_ino != replacement.st_ino or
                   original.st_rdev != replacement.st_rdev
                {
                    try Errors.failLinuxError(Linux.ENODEV)
                }

                keep = true
                return {fd, cast(u32, candidate)}
            }

            let result = EvdevDevice{selected, cast(u32, candidate)}
            selected = -1
            return result
        }

        previous = candidate
    }

    try Errors.failLinuxError(Linux.ENODEV)
    return {-1, 0}
}

public impl Gamepad
{
    // Returns whether a readable evdev gamepad is connected at the index.
    //
    // Indices follow ascending event-node numbers and can change on hotplug or permission changes.
    // Devices must expose BTN_GAMEPAD and absolute X/Y axes; inaccessible devices are not listed.
    func isConnected(padIndex: u32)->bool
    {
        let device = catch openEvdevGamepad(padIndex) { return false }
        Posix.close(device.descriptor)
        return true
    }
}

// Convert the advertised native range without overflowing for full signed 32-bit axis ranges.
internal func normalizeEvdevAxis(info: Linux.input_absinfo, maximum: u16, invert: bool = false)->u32
{
    if info.maximum <= info.minimum
    {
        return 0
    }

    let low      = cast(s64, info.minimum)
    let high     = cast(s64, info.maximum)
    let value    = Math.clamp(cast(s64, info.value), low, high)
    let position = invert ? high - value : value - low
    return cast(u32, position * maximum / (high - low))
}

internal func readRawGamepadState(padIndex: u32)->RawGamepadState fail
{
    let device = try openEvdevGamepad(padIndex)
    defer Posix.close(device.descriptor)
    let fd = device.descriptor
    var keys: [96] u8
    var axes: [8] u8
    discard try evdevRead(fd, Linux.EVIOCGKEY(keys.count), keys)
    discard try evdevRead(fd, Linux.EVIOCGBIT(Linux.EV_ABS, axes.count), axes)
    var result: #returntype
    let mappings = [Linux.BTN_SOUTH, Linux.BTN_EAST, Linux.BTN_WEST, Linux.BTN_NORTH,
                    Linux.BTN_THUMBL, Linux.BTN_THUMBR, Linux.BTN_START, Linux.BTN_SELECT,
                    Linux.BTN_TL, Linux.BTN_TR, Linux.BTN_DPAD_UP, Linux.BTN_DPAD_DOWN,
                    Linux.BTN_DPAD_LEFT, Linux.BTN_DPAD_RIGHT]
    let buttons: [14] RawGamepadButtons = [.A, .B, .X, .Y, .LeftStick, .RightStick, .Start, .Back,
                                           .LeftShoulder, .RightShoulder, .DPadUp, .DPadDown, .DPadLeft, .DPadRight]
    for code, index in mappings where evdevHasBit(keys, code)
    {
        result.buttons |= buttons[index]
    }

    func axis(fd: s32, axes: [..] const u8, code: u32)->Linux.input_absinfo fail
    {
        // The kernel writes the six numbers of the record in their order.
        var values: [6] s32
        if evdevHasBit(axes, code)
        {
            discard try evdevRead(fd, Linux.EVIOCGABS(code), Slice.asMutableBytes(values))
        }

        return {values[0], values[1], values[2], values[3], values[4], values[5]}
    }

    func stick(info: Linux.input_absinfo, invert: bool = false)->s16
    {
        if info.maximum <= info.minimum
        {
            return 0
        }

        return cast(s16, cast(s32, normalizeEvdevAxis(info, 65535, invert)) - 32768)
    }

    result.leftStickX   = stick(try axis(fd, axes, Linux.ABS_X))
    result.leftStickY   = stick(try axis(fd, axes, Linux.ABS_Y), true)
    result.rightStickX  = stick(try axis(fd, axes, Linux.ABS_RX))
    result.rightStickY  = stick(try axis(fd, axes, Linux.ABS_RY), true)
    result.leftTrigger  = cast(u8, normalizeEvdevAxis(try axis(fd, axes, Linux.ABS_Z), 255))
    result.rightTrigger = cast(u8, normalizeEvdevAxis(try axis(fd, axes, Linux.ABS_RZ), 255))
    let hatX = try axis(fd, axes, Linux.ABS_HAT0X)
    let hatY = try axis(fd, axes, Linux.ABS_HAT0Y)
    if hatX.value < 0
    {
        result.buttons |= .DPadLeft
    }

    if hatX.value > 0
    {
        result.buttons |= .DPadRight
    }

    if hatY.value < 0
    {
        result.buttons |= .DPadUp
    }

    if hatY.value > 0
    {
        result.buttons |= .DPadDown
    }

    return result
}
