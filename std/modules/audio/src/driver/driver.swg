using Core, Core.Errors, Swag

#static if #command == Swag.CompilerCommand.Test
{
    enum DriverCreateFailure
    {
        None
        AfterEventInit
        AfterThreadInit
    }

    var g_DriverCreateFailure: DriverCreateFailure

    // Destroy commands that found the voice in use and had to wait for it.
    var g_DriverBlockedDestroys: u32
}

enum UpdateCommand
{
    Register
    Destroy
    UpdateBuffers
}

struct Driver
{
    kind:      DriverKind     // The backend in use, or `.Default` when there is none.
    backend:   maybe IBackend = null
    noSound:   NoSoundBackend
    isCreated: bool

    #static if #os == Swag.TargetOs.Windows
    {
        xAudio2: XAudio2Backend
    }

    #static if #os == Swag.TargetOs.Linux
    {
        fAudio: FAudioBackend
    }

    late allocationAllocator: IAllocator

    updateTh:            Threading.Thread
    wakeupUpdate:        Sync.Event
    mutexVoicesToUpdate: Swag.Mutex
    voicesToUpdate:      Array!{struct { voice: *Voice, command: UpdateCommand }}

    mutexRecycleVoices:   Swag.Mutex
    activeVoices:         Array!{*Voice}
    pendingRecycleVoices: Array!{*Voice}
    toRecycleVoices:      Array!{*Voice}

    mutexBuses: Swag.Mutex
    buses:      Array!{*Bus}

    driverIsClosing: bool
}

internal func updateThreadProc(th: *const Threading.Thread)
{
    let driver = ref g_Driver
    while not th.requestEnd.isRaised()
    {
        // Wait for an update to be requested
        driver.wakeupUpdate.wait()
        if th.requestEnd.isRaised()
        {
            break
        }

        // All pending recycles to actual recycle list
        driver.mutexRecycleVoices.lock()
        for voice in driver.pendingRecycleVoices
        {
            driver.toRecycleVoices.add(voice)
        }

        driver.mutexRecycleVoices.unlock()
        driver.pendingRecycleVoices.clear()

        // Make a copy of the list of voices to update, to reduce contention.
        // The #move resets the array, so re-pin its allocator right away: the next
        // add can come from any thread (main, update, xaudio2 callback), and letting
        // it cache that thread's context allocator would make the buffer bounce
        // between different heaps (allocated on one, freed on another).
        driver.mutexVoicesToUpdate.lock()
        let copyVoices = #move driver.voicesToUpdate
        driver.voicesToUpdate.clear()
        driver.voicesToUpdate.setAllocator(copyVoices.allocator)
        driver.mutexVoicesToUpdate.unlock()

        // Update
        for cmd in copyVoices
        {
            let voice = cmd.voice
            if th.requestEnd.isRaised()
            {
                // The local batch owns these registrations even after shutdown starts.
                // Keep their native resources visible to Driver.destroy.
                if cmd.command == .Register
                {
                    driver.activeVoices.add(voice)
                }

                continue
            }

            switch cmd.command
            {
            case .Register:
                voice.idxInList = cast(u32, driver.activeVoices.count)
                driver.activeVoices.add(voice)

            case .Destroy:
                scope {
                    #static if #command == Swag.CompilerCommand.Test
                    {
                        if not voice.dataMutex.tryLock()
                        {
                            Atomic.add(ref g_DriverBlockedDestroys, 1)
                            voice.dataMutex.lock()
                        }
                    }
                    else
                    {
                        voice.dataMutex.lock()
                    }

                    defer voice.dataMutex.unlock()
                    voice.setState(.PendingDestroy)
                    catch voice.stopNative()
                    catch voice.resetNative()
                    voice.closeBuffer()
                    voice.destroyNative()
                }

                let idx = voice.idxInList
                driver.activeVoices.removeAt(idx)
                if idx != driver.activeVoices.count
                {
                    driver.activeVoices[idx].idxInList = idx
                }

                driver.pendingRecycleVoices.add(voice)

            case .UpdateBuffers:

                // A flush can deliver a late OnBufferEnd callback. Do not let that stale
                // notification repopulate a voice that pause/stop has already taken offline.
                if not voice.hasState(.Playing)
                {
                    continue
                }

                // Update buffer of voice, and stop it if nothing has been updated (end reached)
                if not (catch voice.updateNative() orelse false)
                {
                    voice.closeBuffer()
                    voice.resetState(.Playing)
                }

                // If the voice is no more playing, register it for destruction if necessary
                if not voice.isPlaying() and voice.playFlags.has(.DestroyOnStop)
                {
                    voice.destroy()
                }
            }
        }
    }
}

impl Driver
{
    // Installs the bus and its borrowed parent in this engine's registry.
    mtd createBus(channelCount: u32, parent: maybe *Bus)->*Bus fail
        where .buses keeps parent
        where result keeps parent
        where ends .buses.buffer
    {
        if not .isCreated
        {
            fail BadParameterError{"audio engine is not created"}
        }

        if channelCount == 0
        {
            fail BadParameterError{"bus channel count must be greater than zero"}
        }

        if parent and not parent.handle
        {
            fail BadParameterError{"parent bus is not valid"}
        }

        let allocator = .allocationAllocator
        let bus       = Memory.new!{Bus}(allocator)
        bus.allocationAllocator = allocator
        defer #fail Memory.delete(bus, allocator)
        try .backend!.createBus(bus, channelCount, parent)
        bus.initRouting(channelCount, parent)

        Sync.scopedLock(ref .mutexBuses)
        .buses.add(bus)
        return bus
    }

    private mtd createBackend(kind: DriverKind) fail
    {
        let resolved = kind == .Default ? defaultDriverKind() : kind
        var backend: maybe IBackend = null
        switch resolved
        {
        case .NoSound:
            backend = ref .noSound

        case .XAudio2:
            #static if #os == Swag.TargetOs.Windows
            {
                backend = ref .xAudio2
            }

        case .FAudio:
            #static if #os == Swag.TargetOs.Linux
            {
                backend = ref .fAudio
            }

        case .Default:
            unreachable
        }

        if not backend
        {
            fail UnsupportedFormatError{"audio driver is not available on this system"}
        }

        // The driver names its backend only once it has one, so a backend that gives up half way
        // does not leave a driver that claims to use it.
        try backend.create()
        .backend = backend
        .kind    = resolved
    }

    private mtd destroyBackend()
    {
        if .backend
        {
            .backend.destroy()
        }
    }

    mtd create(kind: DriverKind = .Default) fail
        where ends .activeVoices
        where ends .buses
        where ends .pendingRecycleVoices
        where ends .toRecycleVoices
        where ends .updateTh
        where ends .voicesToUpdate
    {
        Swag.assert(not .isCreated)
        .driverIsClosing     = false
        .allocationAllocator = unwrap (Swag.getContext().defaultAllocator orelse Swag.getContext().allocator)

        // Every driver-owned collection can be mutated on one thread and released
        // on another, so all of them use the engine's stable allocator.
        .voicesToUpdate.setAllocator(.allocationAllocator)
        .activeVoices.setAllocator(.allocationAllocator)
        .pendingRecycleVoices.setAllocator(.allocationAllocator)
        .toRecycleVoices.setAllocator(.allocationAllocator)
        .buses.allocator = .allocationAllocator

        defer #fail .rollbackCreate()
        try .createBackend(kind)

        .wakeupUpdate.init()

        #static if #command == Swag.CompilerCommand.Test
        {
            if g_DriverCreateFailure == .AfterEventInit
            {
                fail BadParameterError{"injected audio driver creation failure"}
            }
        }

        try .updateTh.init(ref updateThreadProc)

        #static if #command == Swag.CompilerCommand.Test
        {
            if g_DriverCreateFailure == .AfterThreadInit
            {
                fail BadParameterError{"injected audio driver creation failure"}
            }
        }

        try .updateTh.start()
        .isCreated = true
    }

    mtd rollbackCreate()
        where ends .activeVoices
        where ends .buses
        where ends .pendingRecycleVoices
        where ends .toRecycleVoices
        where ends .updateTh
        where ends .voicesToUpdate
    {
        if .updateTh.isValid()
        {
            // No update can have been queued yet. Starting an empty body lets the suspended
            // native thread release its inherited context and handle before this value resets.
            .updateTh.userLambda = null
            .updateTh.safeForceEnd()
            catch .updateTh.start()
            .updateTh.wait()
        }

        if .wakeupUpdate.isValid()
        {
            .wakeupUpdate.release()
        }

        .destroyBackend()
        Swag.drop(me, 1)
        Swag.init(me, 1)
    }

    mtd destroy()
    {
        if not .isCreated
        {
            return
        }

        .driverIsClosing = true

        // Halt the backend's audio processing thread first: from here on no mixer
        // pass reads submitted buffers and no voice callback can fire, so the
        // voices below can be destroyed and freed safely.
        .backend!.stopEngine()

        // Force update thread to end
        .updateTh.safeForceEnd()
        .wakeupUpdate.signal()
        .updateTh.wait()
        .wakeupUpdate.release()

        // Be sure no update can come during the closing.
        // If there's a Register update, then register the voice to be destroyed, as it's not
        // yet registered in the active list
        .mutexVoicesToUpdate.lock()
        for cmd in .voicesToUpdate
        {
            if cmd.command == .Register
            {
                .activeVoices.add(cmd.voice)
            }
        }

        .voicesToUpdate.clear()
        .mutexVoicesToUpdate.unlock()

        // Destroy voices lists
        .toRecycleVoices.add(.pendingRecycleVoices.toSlice())
        .pendingRecycleVoices.clear()

        for voice in .toRecycleVoices
        {
            let allocator = voice.allocationAllocator
            Memory.delete(voice, allocator)
        }

        .toRecycleVoices.clear()

        for voice in .activeVoices
        {
            catch voice.stopNative()
            catch voice.resetNative()
            voice.closeBuffer()
            voice.destroyNative()
            let allocator = voice.allocationAllocator
            Memory.delete(voice, allocator)
        }

        .activeVoices.clear()

        // A parent must outlive all its children. Bus.create appends only after its
        // parent exists, and Bus.destroy preserves that order when removing entries.
        while not .buses.isEmpty()
        {
            let bus = .buses.popBack()
            bus.destroyNative()
            let allocator = bus.allocationAllocator
            Memory.delete(bus, allocator)
        }

        .buses.clear()

        .destroyBackend()

        Swag.drop(me, 1)
        Swag.init(me, 1)
    }

    mtd updateVoice(voice: *Voice, cmd: UpdateCommand)
        where .voicesToUpdate keeps voice
        where ends .voicesToUpdate
    {
        // The no-sound driver has no real-time buffer feeding: its playback is advanced
        // deterministically by explicit updateNative() calls (used by tests). Letting the
        // background thread feed its buffers would consume the whole stream instantly and
        // race those checks (e.g. flip isPlaying to false right after play()). Registration
        // and destruction still go through the thread.
        if .kind == .NoSound and cmd == .UpdateBuffers
        {
            return
        }

        .mutexVoicesToUpdate.lock()
        defer .mutexVoicesToUpdate.unlock()
        if .driverIsClosing
        {
            return
        }

        .voicesToUpdate.add({voice, command: cmd})
        .wakeupUpdate.signal()
    }

    mtd createVoice()->*Voice
    {
        var back: maybe *Voice
        .mutexRecycleVoices.lock()
        if not .toRecycleVoices.isEmpty()
        {
            back = .toRecycleVoices.popBack()
        }

        .mutexRecycleVoices.unlock()
        if back
        {
            back.recycle()
        }
        else
        {
            back = Memory.new!{Voice}(.allocationAllocator)
            back.allocationAllocator = .allocationAllocator
            back.streamBuffer.setAllocator(.allocationAllocator)
            back.packetBuffer.setAllocator(.allocationAllocator)
            back.packetScratch.setAllocator(.allocationAllocator)
            for ref buffer in back.decodedBuffers
            {
                buffer.setAllocator(.allocationAllocator)
            }
        }

        return back
    }
}
