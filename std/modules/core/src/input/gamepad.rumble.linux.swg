#global if #os == Swag.TargetOs.Linux
#global namespace Input
#global #[Swag.StrictSafety]

// Kernel effects belong to an open descriptor. Fixed slots avoid borrowing a caller allocator.
private struct EvdevRumble
{
    active:        bool
    index:         u32
    descriptor:    s32
    effect:        s16
    device:        u64
    inode:         u64
    specialDevice: u64
}

// Pads that can rumble at once.
private const MaxRumbles = 16

private var g_RumbleMutex: Swag.Mutex

#[Swag.GuardedBy("g_RumbleMutex")]
private var g_RumbleEffects: [MaxRumbles] EvdevRumble

#[Swag.GuardedBy("g_RumbleMutex")]
private var g_RumbleStopping: bool

#init
{
    Sync.scopedLock(ref g_RumbleMutex)
    g_RumbleStopping = false
}

// Caller holds the mutex. Closing the evdev file removes all effects created through that file.
#[Swag.Trusted("The descriptor of an active slot is one that 'setVibration' opened, and the slot is cleared under the lock")]
private func removeEvdevRumble(index: u32)
    where holds g_RumbleMutex
    where never locks
{
    for i in MaxRumbles
    {
        if g_RumbleEffects[i].active and g_RumbleEffects[i].index == index
        {
            discard Linux.close(g_RumbleEffects[i].descriptor)
            g_RumbleEffects[i] = {}
        }
    }
}

#[Swag.Trusted("Each active slot holds a descriptor that 'setVibration' opened, closed here once")]
#drop
{
    Sync.scopedLock(ref g_RumbleMutex)
    g_RumbleStopping = true
    for i in MaxRumbles
    {
        if g_RumbleEffects[i].active
        {
            discard Linux.close(g_RumbleEffects[i].descriptor)
            g_RumbleEffects[i] = {}
        }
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
    #[Swag.Trusted("The type 'FF_RUMBLE' makes 'effect.u' an 'ff_rumble_effect'. The kernel keeps no address after a call")]
    func setVibration(padIndex: u32, left, right: f32) fail
    {
        try validateGamepadVibrationSpeeds(left, right)
        Sync.scopedLock(ref g_RumbleMutex)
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
        discard try evdevRead(device.descriptor, Linux.EVIOCGBIT(Linux.EV_FF, capabilities.count), capabilities)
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
        try Errors.callLinux(null, Linux.fstat(device.descriptor, ref identity))

        var slot: u32 = MaxRumbles
        for i in MaxRumbles
        {
            if g_RumbleEffects[i].active and g_RumbleEffects[i].index == padIndex
            {
                slot = i
                break
            }
        }

        if slot != MaxRumbles and
           (g_RumbleEffects[slot].device != identity.st_dev or
            g_RumbleEffects[slot].inode != identity.st_ino or
            g_RumbleEffects[slot].specialDevice != identity.st_rdev)
        {
            removeEvdevRumble(padIndex)
            slot = MaxRumbles
        }

        if slot == MaxRumbles
        {
            for i in MaxRumbles
            {
                if not g_RumbleEffects[i].active
                {
                    slot = i
                    break
                }
            }

            if slot == MaxRumbles
            {
                try Errors.failLinuxError(Linux.ENOSPC)
            }

            g_RumbleEffects[slot] = EvdevRumble{active: true, index: padIndex, descriptor: device.descriptor, effect: -1, device: identity.st_dev, inode: identity.st_ino, specialDevice: identity.st_rdev}
            adopted = true
        }

        let active = ref g_RumbleEffects[slot]
        var effect: Linux.ff_effect
        effect.type = Linux.FF_RUMBLE
        effect.id   = active.effect

        // A zero replay length requests continuous playback; closing the descriptor stops it.
        let rumble = cast(*Linux.ff_rumble_effect, cast(*void, ref effect.u))
        rumble.strong_magnitude = strong
        rumble.weak_magnitude   = weak
        discard try Errors.callLinux(null, Linux.ioctl(active.descriptor, Linux.EVIOCSFF, ref effect))
        if effect.id < 0
        {
            try Errors.failLinuxError(Linux.EIO)
        }

        active.effect = effect.id
        var event = Linux.input_event{type: Linux.EV_FF, code: cast(u16, effect.id), value: 1}
        if try Errors.callLinux(null, Linux.write(active.descriptor, ref event, #sizeof(event))) != #sizeof(event)
        {
            try Errors.failLinuxError(Linux.EIO)
        }
    }
}
