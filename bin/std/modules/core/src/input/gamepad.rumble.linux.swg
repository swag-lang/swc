#global #[Swag.Proven(.BoundCheck)]
#global if #os == Swag.TargetOs.Linux
#global namespace Input

// Kernel effects belong to an open descriptor. Native storage avoids borrowing a caller allocator.
private struct EvdevRumble
{
    next:          maybe *EvdevRumble
    index:         u32
    descriptor:    s32
    effect:        s16
    device:        u64
    inode:         u64
    specialDevice: u64
}

private var g_RumbleMutex:    Swag.Mutex
private var g_RumbleEffects:  maybe *EvdevRumble
private var g_RumbleStopping: bool

#init
{
    g_RumbleMutex.lock()
    g_RumbleStopping = false
    g_RumbleMutex.unlock()
}

// Caller holds the mutex. Closing the evdev file removes all effects created through that file.
private func removeEvdevRumble(index: u32)
{
    var link = ref g_RumbleEffects
    for
    {
        let state = deref link
        if not state
        {
            return
        }

        if state.index == index
        {
            deref link = state.next
            discard Linux.close(state.descriptor)
            Linux.free(state)
            return
        }

        link = ref state.next
    }
}

#drop
{
    g_RumbleMutex.lock()
    defer g_RumbleMutex.unlock()
    g_RumbleStopping = true
    for
    {
        let state = g_RumbleEffects
        if not state
        {
            break
        }

        removeEvdevRumble(state.index)
    }
}

public impl Gamepad
{
    // Sets evdev strong/weak rumble intensities, clamping finite speeds to 0..1.
    //
    // Requires a writable device advertising FF_RUMBLE. Linux maps left to the strong motor
    // and right to the weak motor; physical placement is device-specific. Zero stops and releases
    // an owned effect. Otherwise the effect remains until updated, stopped, disconnected or Core
    // shutdown. Non-finite speeds fail before device access. A native failure releases that
    // slot's previous effect. Hotplug may renumber slots.
    func setVibration(padIndex: u32, left, right: f32) fail
    {
        try validateGamepadVibrationSpeeds(left, right)
        g_RumbleMutex.lock()
        defer g_RumbleMutex.unlock()
        if g_RumbleStopping
        {
            fail Errors.BadParameterError{"gamepad services have shut down"}
        }

        defer #fail removeEvdevRumble(padIndex)
        let device  = try openEvdevGamepad(padIndex, writable: true)
        var adopted = false
        defer if not adopted
        {
            discard Linux.close(device.descriptor)
        }

        var capabilities: [16] u8
        discard try evdevIoctl(device.descriptor, Linux.EVIOCGBIT(Linux.EV_FF, capabilities.count), ref capabilities)
        if not evdevHasBit(capabilities, Linux.FF_RUMBLE)
        {
            try Errors.failLinuxError(Linux.ENOTSUP)
        }

        let strong = cast(u16, Math.saturate(left) * 65535)
        let weak   = cast(u16, Math.saturate(right) * 65535)
        if strong == 0 and weak == 0
        {
            removeEvdevRumble(padIndex)
            return
        }

        var identity: Linux.stat
        if Linux.fstat(device.descriptor, ref identity) != 0
        {
            try Errors.failLinuxError(Linux.errno())
        }

        var state = g_RumbleEffects
        while state and state.index != padIndex
        {
            state = state.next
        }

        if state and
           (state.device != identity.st_dev or
            state.inode != identity.st_ino or
            state.specialDevice != identity.st_rdev)
        {
            removeEvdevRumble(padIndex)
            state = null
        }

        if not state
        {
            let memory = Linux.calloc(1, #sizeof(EvdevRumble))
            if not memory
            {
                try Errors.failLinuxError(Linux.ENOMEM)
            }

            let created = cast(*EvdevRumble, unwrap memory)
            created.index         = padIndex
            created.descriptor    = device.descriptor
            created.effect        = -1
            created.device        = identity.st_dev
            created.inode         = identity.st_ino
            created.specialDevice = identity.st_rdev
            created.next          = g_RumbleEffects
            g_RumbleEffects       = created
            state                 = created
            adopted               = true
        }

        let active = state
        var effect: Linux.ff_effect
        effect.type = Linux.FF_RUMBLE
        effect.id   = active.effect

        // A zero replay length requests continuous playback; closing the descriptor stops it.
        let rumble = cast(*Linux.ff_rumble_effect, cast(*void, ref effect.u))
        rumble.strong_magnitude = strong
        rumble.weak_magnitude   = weak
        discard try evdevIoctl(active.descriptor, Linux.EVIOCSFF, ref effect)
        if effect.id < 0
        {
            try Errors.failLinuxError(Linux.EIO)
        }

        active.effect = effect.id
        var event = Linux.input_event{type: Linux.EV_FF, code: cast(u16, effect.id), value: 1}
        for
        {
            let written = Linux.write(active.descriptor, ref event, #sizeof(event))
            if written == #sizeof(event)
            {
                return
            }

            if written < 0
            {
                let error = Linux.errno()
                if error == Linux.EINTR
                {
                    continue
                }

                try Errors.failLinuxError(error)
            }

            try Errors.failLinuxError(Linux.EIO)
        }
    }
}
