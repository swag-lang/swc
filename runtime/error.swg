using Swag

////////////////////////////////////////////////////////////

namespace Swag
{
    // Owns a captured error beyond its original catch scope.
    //
    // A default value is empty. Capture a caught value while its scope is still alive, then
    // use [[Swag.Error.raise]] to propagate or inspect the same dynamic error type later.
    // Copying an owner shares its retained payload; resetting one copy leaves the others valid.
    // Copied runtime message storage survives the originating context and thread.
    //
    // Capturing copies the payload using its ordinary copy behavior. Other borrowed fields
    // still require their original owners, and every backing allocator must outlive all error
    // owners and raised captures that use it. Synchronize publication and access to the same
    // owner across threads. Distinct copies can be used independently when the payload's copy
    // and destruction behavior and its allocators support those threads.
    //
    // ```swag
    // var saved: Swag.Error
    // scope
    // {
    //     catch { fail 42_s32 } as e { saved.capture(e) }
    // }
    // let error = saved.value()
    // Swag.assert(error is s32)
    // ```
    #[Opaque]
    public struct Error
    {
        private record: maybe *ErrorRecord
    }

    public impl Error
    {
        // Releases this owner's reference when it leaves scope.
        mtd opDrop()
        {
            let record = .record
            .record = null
            __releaseErrRecord(record)
        }

        // Shares the retained payload with the copied owner.
        mtd opPostCopy()
        {
            if .record
            {
                .record.references.add(1)
            }
        }

        // Replaces the retained error with a copy of a live caught value.
        //
        // Pass the handler binding while its catch scope is alive on the current thread.
        // Copy an existing owner directly instead of capturing its [[Swag.Error.value]] view.
        // Its dynamic payload and copied message storage are retained independently of that
        // scope. A null value resets this owner. The new copy is published before the old one
        // drops, so a capture from its cleanup takes effect afterward.
        mtd capture(error: maybe any)
        {
            var record: maybe *ErrorRecord
            if error
            {
                record = __copyErrRecord(error)
            }

            let previous = .record
            .record = record
            __releaseErrRecord(previous)
        }

        // Releases this owner's current reference and clears it before payload cleanup runs.
        // An error captured by that cleanup remains owned by this value.
        //
        // Other owner copies and errors already raised from them remain valid.
        #[BorrowSummary(0, reallocates: 1)]
        mtd reset()
        {
            let record = .record
            .record = null
            __releaseErrRecord(record)
        }

        // Reports whether this owner has no retained error.
        mtd const isEmpty()->bool => .record == null

        // Borrows the retained dynamic error, or returns null when this owner is empty.
        //
        // The view and pointers derived from it stay valid until this owner is reset,
        // replaced, or dropped. Copy the owner when the error must live independently.
        #[BorrowSummary(1, returnsPayload: 1, observesExternal: false)]
        mtd const value()->maybe any
        {
            return .record?.value
        }

        // Raises a copy of the retained error, or succeeds when this owner is empty.
        //
        // The raised value preserves its dynamic type and copied message storage. This owner
        // stays valid and can be raised again. To inspect it, catch this call and inspect that
        // lexical capture; the new capture survives a reset or drop of this owner.
        mtd const raise() fail
        {
            if .record
            {
                __setOwnedErrRecord(.record)
            }
        }
    }

    // Runtime-only owners. An 'any' remains a borrowed view; the compiler gives each catch
    // capture a hidden lexical owner, and each handler a temporary owner for every exit path.
    #[NoDoc]
    struct ErrorMessageArena
    {
        references: AtomicValue!{u64}
        allocator:  IAllocator
        storage:    ScratchAllocator
        retained:   maybe *ErrorMessageLink
    }

    #[NoDoc]
    struct ErrorMessageLink
    {
        references:  AtomicValue!{u64}
        allocator:   IAllocator
        arena:       *ErrorMessageArena
        next:        maybe *ErrorMessageLink
        releaseNext: maybe *ErrorMessageLink     // Iterative destruction continuation after references reach zero.
    }

    #[NoDoc]
    struct ErrorRecord
    {
        references: AtomicValue!{u64}
        allocator:  IAllocator
        value:      maybe any
        messages:   maybe *ErrorMessageLink
    }

    #[NoDoc, NoCopy]
    struct ErrorCapture
    {
        record:        maybe *ErrorRecord
        context:       maybe *Context
        previous:      maybe *ErrorCapture
        next:          maybe *ErrorCapture
        previousError: maybe any
        handler:       bool
    }

    impl ErrorCapture
    {
        mtd opDrop()
        {
            let record  = .record
            let context = .context
            if context
            {
                if .previous
                {
                    .previous.next = .next
                }
                else
                {
                    context.errorCaptures = .next
                }

                if .next
                {
                    .next.previous = .previous
                }

                if .handler
                {
                    if record and context.curError.buffer == record.value.buffer
                    {
                        context.curError = .previousError
                    }

                    // Implicit drops run inside their own error-preservation frame. Do not
                    // let its later pop restore the just-dismissed handler's borrowed view.
                    for index in context.errorIndex
                    {
                        let saved = ref __errorValue(context, index).pushCurError
                        if record and (deref saved).buffer == record.value.buffer
                        {
                            deref saved = .previousError
                        }
                    }
                }
            }

            Swag.init(me, 1)
            __releaseErrRecord(record)
        }
    }

    // What [[catchPanic]] reports about the call it made.
    public struct CaughtPanic
    {
        public
        {
            raised: bool     // Whether the call panicked
            loc:    SourceCodeLocation     // Where the panic was raised
        }

        length: u32
        buffer: [256] u8
    }

    public impl CaughtPanic
    {
        // Returns the panic message, cut to at most 256 bytes without splitting a character.
        // It is empty when the call did not panic.
        mtd const message()->string => Swag.makeString(ref .buffer[0], .length)
    }

    // Calls `fn` and reports whether it panicked.
    //
    // A panic abandons every frame between it and this call: their 'defer' statements and
    // destructors do not run, and whatever they held stays as it was. The context allocator is the one
    // of before the call again. Catch a panic to check
    // that a test raised it, never to recover from one. Only a panic raised on the current
    // context is caught. In a test, a hardware fault inside the call, such as a read of a freed
    // electric block, is caught the same way and reported as "memory access violation".
    //
    // ```swag
    // let caught = Swag.catchPanic(func() { Swag.panic("stop", #curlocation) })
    // Swag.assert(caught.raised and caught.message() == "stop")
    // ```
    public func catchPanic(fn: func||())->CaughtPanic
    {
        var frame: PanicCatchFrame
        let cxt = Swag.getContext()
        frame.valueBorrowCheckpoint = __valueBorrowCheckpoint()
        frame.previousHook          = cxt.panic
        frame.previousFrame         = cxt.panicCatch
        frame.errorCaptures         = cxt.errorCaptures
        frame.errorIndex            = cxt.errorIndex
        frame.traceIndex            = cxt.traceIndex
        frame.hasError              = cxt.hasError
        frame.allocator             = cxt.allocator
        frame.cancelScope           = cxt.cancelScope

        cxt.panic      = ref catchPanicHook
        cxt.panicCatch = ref frame
        __hostCatchCall(ref frame.resumeStorage[0], ref frame.caught.raised, fn)
        cxt.panic      = frame.previousHook
        cxt.panicCatch = frame.previousFrame
        return frame.caught
    }

    impl Context
    {
        // Releases error state and copied messages after this context's work has finished.
        //
        // Call on the current context after its callbacks and handled operations have returned,
        // before replacing or destroying it. No lexical catch capture may still use this context.
        // An error already transported elsewhere retains the message storage it owns.
        public mtd releaseErrorStorage()
        {
            Swag.assert(.errorIndex == 0 and .errorCaptures == null)
            __releaseErrContext(me)
        }

        // Forgets the state a copied context still shares with the thread it was copied from.
        //
        // A context copied to start another thread keeps its settings -- allocators, flags,
        // capacities -- but must own its scratch blocks and error state, and must not point at
        // the creator's innermost panic catch or at the work the creator was running. Call it on
        // the copy before the new thread uses it, then give the scratch allocators their capacity.
        public mtd resetThreadState()
        {
            Swag.init(ref .tempAllocator, 1)
            Swag.init(ref .errorAllocator, 1)
            Swag.init(.errorLevels.buffer, .errorLevels.count)
            .errorBlocks     = null
            .curError        = null
            .errorCaptures   = null
            .hasError        = 0
            .errorIndex      = 0
            .traceIndex      = 0
            .panicStackCount = 0
            .panicCatch      = null
            .cancelScope     = null
        }
    }
}

private struct PanicCatchFrame
{
    valueBorrowCheckpoint: u64
    resumeStorage:         [HostResumeStorageSize] u8
    caught:                CaughtPanic
    previousHook:          maybe func(maybe string, SourceCodeLocation)
    previousFrame:         maybe *void
    errorCaptures:         maybe *ErrorCapture
    errorIndex:            u32
    traceIndex:            u32
    hasError:              u32
    allocator:             maybe IAllocator
    cancelScope:           maybe *CancelScope
}

#[Swag.NoReturn]
private func catchPanicHook(message: maybe string, loc: SourceCodeLocation)
{
    let cxt   = Swag.getContext()
    let frame = cast(*PanicCatchFrame, unwrap cxt.panicCatch)

    // The message can live in a frame the resume abandons.
    let text = __clipPanicText(message, #sizeof(frame.caught.buffer))
    if text.count
    {
        Swag.memcpy(ref frame.caught.buffer[0], text.buffer, text.count)
        frame.caught.length = cast(u32, text.count)
    }

    frame.caught.loc = loc

    // The abandoned frames own the captures pushed after the catch started, and their stack
    // slots are about to be reused.
    while cxt.errorCaptures != frame.errorCaptures
    {
        let capture = unwrap cxt.errorCaptures
        cxt.errorCaptures = capture.next
        capture.opDrop()
    }

    cxt.errorIndex = frame.errorIndex
    cxt.traceIndex = frame.traceIndex
    cxt.hasError   = frame.hasError

    // They can also have installed an allocator, or be in a task that this thread ran.
    cxt.allocator   = frame.allocator
    cxt.cancelScope = frame.cancelScope

    frame.caught.raised = true
    __valueBorrowReset(frame.valueBorrowCheckpoint)
    __hostResume(ref frame.resumeStorage[0])
}

private func __runtimeTypeAlignment(size: u32)->u32
{
    var result = 1_u32
    while result < size and result <= Swag.U32.Max / 2
    {
        result *= 2
    }

    return result
}

private func __allocateErrMemory(allocator: IAllocator, size: u64, alignment: u32 = 0)->*void
{
    var request: AllocatorRequest
    request.size      = Swag.max(size, 1_u64)
    request.alignment = alignment
    allocator.alloc(ref request)
    if not request.address
    {
        Swag.panic("cannot allocate error storage", #curlocation)
    }

    return request.address
}

private func __freeErrMemory(allocator: IAllocator, data: *void, size: u64)
{
    var request: AllocatorRequest
    request.address = data
    request.size    = Swag.max(size, 1_u64)
    allocator.free(ref request)
}

private func __destroyErrArena(arena: *ErrorMessageArena)->maybe *ErrorMessageLink
{
    let allocator = arena.allocator
    let retained  = arena.retained
    arena.storage.release()
    __freeErrMemory(allocator, arena, #sizeof(ErrorMessageArena))
    return retained
}

private func __releaseErrArena(arena: *ErrorMessageArena)
{
    if arena.references.sub(1) != 1
    {
        return
    }

    __releaseErrMessages(__destroyErrArena(arena))
}

// While the originating context lives, its ScratchAllocator owns the ordinary bump buffer
// and tracked spills. Releasing it detaches those blocks into the arena, so worker teardown
// cannot invalidate a message still reachable through a transported error.
private func __detachErrMessages(storage: *ScratchAllocator)
{
    let arena = cast(*ErrorMessageArena, unwrap storage.releaseOwner)
    Swag.memcpy(ref arena.storage, storage, #sizeof(ScratchAllocator))
    arena.storage.releaseOwner = null
    arena.storage.releaseHook  = null
    storage.releaseOwner       = null
    storage.releaseHook        = null
    storage.forgetStorage()
    __releaseErrArena(arena)
}

private func __errMessages(storage: *ScratchAllocator)->maybe *ErrorMessageArena
{
    if storage.releaseOwner
    {
        return cast(*ErrorMessageArena, storage.releaseOwner)
    }

    if not storage.block and not storage.firstLeak
    {
        return null
    }

    let allocator = unwrap storage.allocator
    let arena     = cast(*ErrorMessageArena, __allocateErrMemory(allocator, #sizeof(ErrorMessageArena)))
    deref arena = ErrorMessageArena{allocator: allocator}
    arena.references.store(1)
    storage.releaseOwner = arena
    storage.releaseHook  = ref __detachErrMessages
    return arena
}

private func __releaseErrMessages(first: maybe *ErrorMessageLink)
{
    var link = first
    var pending: maybe *ErrorMessageLink
    for
    {
        if link
        {
            let retired = link
            if retired.references.sub(1) != 1
            {
                link = null
            }
            else
            {
                let arena = retired.arena
                if arena.references.sub(1) == 1
                {
                    let retained = __destroyErrArena(arena)
                    if retained
                    {
                        // This link has no remaining readers. Reuse it as a continuation
                        // instead of recursing once per successful handled operation.
                        retired.releaseNext = pending
                        pending = retired
                        link    = retained
                        continue
                    }
                }

                let next = retired.next
                __freeErrMemory(#copy retired.allocator, retired, #sizeof(ErrorMessageLink))
                link = next
                continue
            }
        }

        if not pending
        {
            return
        }

        let resume = pending
        pending = resume.releaseNext
        link    = resume.next
        __freeErrMemory(#copy resume.allocator, resume, #sizeof(ErrorMessageLink))
    }
}

// The incoming chain's reference is transferred into the new head, or returned unchanged
// when it already leases this arena. Sharing a head elsewhere requires its own reference.
private func __prependErrArena(messages: maybe *ErrorMessageLink, arena: *ErrorMessageArena, allocator: IAllocator)->*ErrorMessageLink
{
    var known = messages
    while known
    {
        if known.arena == arena
        {
            return unwrap messages
        }

        known = known.next
    }

    let link = cast(*ErrorMessageLink, __allocateErrMemory(allocator, #sizeof(ErrorMessageLink)))
    deref link = ErrorMessageLink{allocator: allocator, arena: arena, next: messages}
    link.references.store(1)
    arena.references.add(1)
    return link
}

private func __retainErrFrameMessages(record: *ErrorRecord)
{
    let context = Swag.getContext()
    let current = __errMessages(ref context.errorAllocator)
    if current
    {
        record.messages = __prependErrArena(record.messages, current, record.allocator)
    }

    // A failure can refer to copied text made before its catch/expect operand began. Keep
    // those ancestor arenas too; their own context lease still protects unraised plain views.
    for index in context.errorIndex
    {
        let parent = __errMessages(ref __errorValue(context, index).pushErrorAllocator)
        if parent
        {
            record.messages = __prependErrArena(record.messages, parent, record.allocator)
        }
    }
}

private func __finishErrStorage(context: *Context, failed: bool)
{
    if not context.errorIndex
    {
        return
    }

    let current = ref context.errorAllocator
    let parent  = ref __errorValue(context, context.errorIndex - 1).pushErrorAllocator
    if failed or (not current.block and not current.firstLeak and not current.releaseOwner)
    {
        // A failed operand's record already owns its new messages. End the context's lease
        // now; repeated dismissed failures then reclaim each arena at the last owner drop.
        current.release()
        Swag.memcpy(current, parent, #sizeof(ScratchAllocator))
        Swag.init(parent, 1)
        return
    }

    // Success can return a plain copied string. Keep its child buffer as current storage and
    // retain the older parent blocks from it, preserving both views until the enclosing frame
    // finishes. Empty child frames above avoid building an unnecessary arena chain.
    let parentArena = __errMessages(parent)
    if parentArena
    {
        let childArena = unwrap __errMessages(current)
        childArena.retained = __prependErrArena(childArena.retained, parentArena, childArena.allocator)
    }

    parent.release()
}

func __releaseErrRecord(record: maybe *ErrorRecord)
{
    if not record or record.references.sub(1) != 1
    {
        return
    }

    let allocator = record.allocator
    let value     = record.value
    let size      = cast(u64, Swag.kindOf(value).sizeof)
    __dropErr(value)
    __freeErrMemory(allocator, unwrap value.buffer, size)
    __releaseErrMessages(record.messages)
    __freeErrMemory(allocator, record, #sizeof(ErrorRecord))
}

private func __findErrRecord(data: *void)->maybe *ErrorRecord
{
    let context = Swag.getContext()
    for ref slot in context.errorLevels
    {
        if slot.record and slot.value.buffer == data
        {
            return slot.record
        }
    }

    var block = context.errorBlocks
    while block
    {
        for ref slot in block.values
        {
            if slot.record and slot.value.buffer == data
            {
                return slot.record
            }
        }

        block = block.next
    }

    var capture = context.errorCaptures
    while capture
    {
        if capture.record and capture.record.value.buffer == data
        {
            return capture.record
        }

        capture = capture.next
    }

    return null
}

private func __copyErrRaw(data: *void, type: typeinfo, source: maybe *ErrorRecord)->*ErrorRecord
{
    let context = Swag.getContext()
    if not context.errorAllocator.capacity
    {
        context.errorAllocator.setCapacity(cast(u64, __buildCfg.errorAllocatorCapacity), __runtimeAllocator())
    }

    let allocator = unwrap context.errorAllocator.allocator
    let record    = cast(*ErrorRecord, __allocateErrMemory(allocator, #sizeof(ErrorRecord)))
    deref record = ErrorRecord{allocator: allocator}
    record.references.store(1)
    if source and source.messages
    {
        let messages = source.messages
        record.messages = messages
        messages.references.add(1)
    }

    let ptr = __allocateErrMemory(allocator, cast(u64, type.sizeof), __runtimeTypeAlignment(type.sizeof))
    Swag.memcpy(ptr, data, cast(u64, type.sizeof))
    if type is Swag.TypeInfoStruct as info
    {
        if info.opPostCopy
        {
            info.opPostCopy(ptr)
        }
    }

    record.value = Swag.makeAny(ptr, type)
    __retainErrFrameMessages(record)
    return record
}

func __copyErrRecord(error: any)->*ErrorRecord
{
    return __copyErrRaw(error.buffer, Swag.kindOf(error), __findErrRecord(error.buffer))
}

func __copyOwnedErrRecord(source: *ErrorRecord)->*ErrorRecord
{
    return __copyErrRaw(unwrap source.value.buffer, Swag.kindOf(source.value), source)
}

private func __installErrRecord(record: *ErrorRecord)
{
    let context  = Swag.getContext()
    let slot     = __errorValue(context, context.errorIndex)
    let previous = slot.record
    slot.record      = record
    slot.value       = record.value
    context.hasError = 1
    __releaseErrRecord(previous)
}

func __setOwnedErrRecord(source: *ErrorRecord)
{
    __installErrRecord(__copyOwnedErrRecord(source))
}

func __dropErr(err: maybe any)
{
    if err == null
    {
        return
    }

    let data = err.buffer
    if Swag.kindOf(err) is Swag.TypeInfoStruct as type
    {
        if type.opDrop
        {
            type.opDrop(data)
        }
    }
}

func __setErrRaw(data: *void, type: typeinfo)
{
    if type is Swag.TypeInfoNative as native where native.nativeKind == .Any
    {
        __setErr(deref cast(*const any, data))
        return
    }

    // Copy before releasing the old slot: a rethrow can read that very payload.
    __installErrRecord(__copyErrRaw(data, type, __findErrRecord(data)))
}

func __setErr(err: any)
{
    let data = err.buffer
    let type = Swag.kindOf(err)
    __setErrRaw(data, type)
}

func __hasErr()->bool => Swag.getContext().hasError != 0

// Whether a failure is in flight, which is what a 'defer #fail' runs on and a 'defer #nofail'
// stays out of.
func __isErrContext()->bool
{
    let cxt = Swag.getContext()
    if cxt.hasError != 0 or cxt.curError != null
    {
        return true
    }

    // Cleanup that unwinds a failure runs with that failure parked one frame below. The flag
    // every fallible call is tested against has to be down for the duration, so the cleanup can
    // call fallible code and dismiss errors of its own, but the failure is still the reason the
    // cleanup is running and a '#fail' defer must see it.
    return cxt.errorIndex != 0 and __errorValue(cxt, cxt.errorIndex - 1).pushHasError != 0
}

func __pushErr()
{
    let cxt   = Swag.getContext()
    let frame = __errorValue(cxt, cxt.errorIndex)
    Swag.memcpy(ref frame.pushErrorAllocator, ref cxt.errorAllocator, #sizeof(ScratchAllocator))
    Swag.init(ref cxt.errorAllocator, 1)
    cxt.errorAllocator.inheritSettings(ref frame.pushErrorAllocator)
    frame.pushTraceIndex = cast(u32, cxt.traceIndex)
    frame.pushHasError   = cxt.hasError

    // The handler's ErrorCapture owns this view while nested cleanup runs.
    Swag.memcpy(ref frame.pushCurError, ref cxt.curError, #sizeof(maybe any))

    cxt.hasError   = 0
    cxt.curError   = null
    cxt.errorIndex += 1
}

func __popErr()
{
    let cxt    = Swag.getContext()
    let failed = cxt.hasError != 0
    let slot   = __errorValue(cxt, cxt.errorIndex)
    let record = slot.record
    slot.record = null
    slot.value  = null
    __releaseErrRecord(record)
    __finishErrStorage(cxt, failed)

    cxt.errorIndex -= 1

    let frame = __errorValue(cxt, cxt.errorIndex)
    cxt.hasError = frame.pushHasError
    Swag.memcpy(ref cxt.curError, ref frame.pushCurError, #sizeof(maybe any))
    Swag.memset(ref frame.pushCurError, 0, #sizeof(maybe any))
    cxt.traceIndex = frame.pushTraceIndex

    // The frame is no longer live, so what it recorded must not be read by the '#fail' lookup in
    // '__isErrContext': left set, it would answer for a frame that was popped long ago.
    frame.pushHasError = 0
}

// Kept as a runtime helper for callers that explicitly dismiss the ambient failure.
// Compiler-generated handlers use ErrorCapture.opDrop so every exit path also releases it.
func __endErr()
{
    Swag.getContext().curError = null
}

// The visible capture borrows a payload retained by its hidden lexical owner.
func __bindErr(dst: *maybe any, owner: *ErrorCapture)
{
    let context = Swag.getContext()
    let handler = context.errorCaptures
    deref dst = null
    if not handler or not handler.handler or not handler.record
    {
        return
    }

    let record = handler.record
    owner.record = record
    deref dst    = record.value
    record.references.add(1)
    __registerErrCapture(owner, context)
}

// Fill an explicit error owner from this catch's handled record, or clear it on success.
#[Swag.BorrowSummary(0, reallocates: 1)]
func __storeErr(owner: *Error)
{
    let handler = Swag.getContext().errorCaptures
    var record: maybe *ErrorRecord
    if handler and handler.handler and handler.record
    {
        record = handler.record
    }

    if record
    {
        record.references.add(1)
    }

    owner.reset()
    owner.record = record
}

// Initialize a handler's capture owner before '__bindErr' attaches its borrowed view.
func __clearErr(dst: *maybe any, owner: *ErrorCapture)
{
    owner.opDrop()
    deref dst = null
}

private func __registerErrCapture(owner: *ErrorCapture, context: *Context)
{
    owner.context = context
    owner.next    = context.errorCaptures
    if owner.next
    {
        owner.next.previous = owner
    }

    context.errorCaptures = owner
}

func __catchErr(owner: *ErrorCapture)
{
    let context = Swag.getContext()
    owner.handler = context.hasError != 0
    if context.errorIndex
    {
        owner.previousError = __errorValue(context, context.errorIndex - 1).pushCurError
    }

    let slot = __errorValue(context, context.errorIndex)
    if context.hasError
    {
        let record = unwrap slot.record
        owner.record = record

        // Failure defers can have added or merged message storage since the error was raised.
        __retainErrFrameMessages(record)
        context.curError = slot.value
    }
    else
    {
        context.curError = owner.previousError
        __releaseErrRecord(slot.record)
    }

    slot.record = null
    slot.value  = null
    __finishErrStorage(context, owner.handler)
    context.hasError = 0
    if context.errorIndex
    {
        context.errorIndex -= 1
        let frame = __errorValue(context, context.errorIndex)
        frame.pushHasError = 0
        frame.pushCurError = null
    }

    __registerErrCapture(owner, context)
}

// Context shutdown can still encounter an unconsumed raised value after a panic/test reset.
// Lexical captures normally have left already; detaching the message allocator below keeps
// any explicitly transported record alive independently of this context.
func __releaseErrContext(context: *Context)
{
    for ref slot in context.errorLevels
    {
        __releaseErrLevel(slot)
    }

    var block = context.errorBlocks
    while block
    {
        for ref slot in block.values
        {
            __releaseErrLevel(slot)
        }

        block = block.next
    }

    context.curError   = null
    context.hasError   = 0
    context.errorIndex = 0

    for ref slot in context.errorLevels
    {
        slot.pushErrorAllocator.release()
    }

    block = context.errorBlocks
    context.errorBlocks = null
    while block
    {
        for ref slot in block.values
        {
            slot.pushErrorAllocator.release()
        }

        let next = block.next
        __freeErrMemory(#copy block.allocator, block, #sizeof(ErrorBlock))
        block = next
    }

    context.errorAllocator.release()
}

private func __releaseErrLevel(slot: *ErrorValue)
{
    let record = slot.record
    slot.record       = null
    slot.value        = null
    slot.pushCurError = null
    slot.pushHasError = 0
    __releaseErrRecord(record)
}

// The level of the error stack at `index`, allocating the blocks that lead to it on first use.
func __errorValue(context: *Context, index: u32)->*ErrorValue
{
    if index < ErrorInlineCount
    {
        return ref context.errorLevels[index]
    }

    var link  = ref context.errorBlocks
    var first = ErrorInlineCount
    for
    {
        if not deref link
        {
            deref link = __allocateErrorBlock()
        }

        let block = unwrap deref link
        if index - first < ErrorBlockCount
        {
            return ref block.values[index - first]
        }

        first += ErrorBlockCount
        link  = ref block.next
    }
}

// The stack outlives any allocator a scope installs for itself, so it comes from the default one.
private func __allocateErrorBlock()->*ErrorBlock
{
    let context   = Swag.getContext()
    let allocator = context.defaultAllocator orelse __runtimeAllocator()
    let block     = cast(*ErrorBlock, __allocateErrMemory(allocator, #sizeof(ErrorBlock)))
    deref block = ErrorBlock{allocator: allocator}
    return block
}

// Native test recovery abandons the failed stack instead of unwinding it. Consume its lexical
// owners while their addresses are still live; a later test must never inspect that old stack.
func __abandonErrCaptures(context: *Context)
{
    while context.errorCaptures
    {
        let capture = context.errorCaptures
        context.errorCaptures = capture.next
        capture.opDrop()
    }

    __releaseErrContext(context)
}

func __failedCast() fail
{
    fail Swag.BaseError{"source value cannot be converted to the requested type"}
}

#[Swag.NoReturn]
func __failedExpect(loc: SourceCodeLocation)
{
    let cxt    = Swag.getContext()
    let raised = __errorValue(cxt, cxt.errorIndex).value
    let type   = Swag.kindOf(raised)

    // The type name and the message are each cut to 128 bytes; the rest is fixed text.
    var buffer:  [512] u8
    let message: [*] u8 = ref buffer[0]
    var cursor = __appendPanicText(message, "uncaught runtime error [[")
    cursor = __appendPanicText(cursor, __clipPanicText(type.fullname, 128))
    cursor = __appendPanicText(cursor, "]]")

    if type is Swag.TypeInfoStruct as typeStruct
    {
        let fields = typeStruct.fields
        if type == Swag.BaseError or
           (fields != null and fields.count > 0 and fields[0].pointedType() == Swag.BaseError)
        {
            let text = __clipPanicText(cast(*const Swag.BaseError, unwrap raised.buffer).message, 128)
            if text.count
            {
                cursor = __appendPanicText(cursor, " $ ")
                cursor = __appendPanicText(cursor, text)
            }
        }
    }

    cxt.hasError = 0
    Swag.panic(Swag.makeString(message, cast(u64, cursor - message)), loc)
}

func __stackTrace(loc: SourceCodeLocation)
{
    let cxt = Swag.getContext()
    if cxt.traceIndex >= MaxTraces
    {
        return
    }

    cxt.traces[cxt.traceIndex] = loc
    cxt.traceIndex += 1
}

// Raises a compiler error at the given source location. Does nothing outside compile-time execution.
func compilerError(message: string, loc: SourceCodeLocation)
{
    if Swag.jit()
    {
        __raiseException666(message, loc, .Error)
    }
}

// Raises a compiler warning at the given source location. Does nothing outside compile-time execution.
func compilerWarning(message: string, loc: SourceCodeLocation)
{
    if Swag.jit()
    {
        __raiseException666(message, loc, .Warning)
    }
}

// Print a full panic report: banner, message, source location and both stack traces.
// Shared by the default panic path below and by the native #test runner, whose panic
// hook reports a failing test with the exact same output before resuming the runner.
func __printPanicReport(message: maybe string, loc: SourceCodeLocation)
{
    let cxt = Swag.getContext()

    Swag.print("\nruntime panic\n")
    Swag.print("-------------\n")
    Swag.print("message: ", message, "\n")
    Swag.print("source:  ", loc.fileName, ":", loc.lineStart, ":", loc.colStart, "\n\n")

    // Print the error stack trace if available
    if cxt.traceIndex
    {
        Swag.print("error trace\n")
        for var i = cast(s32, cxt.traceIndex) - 1; i >= 0; i -= 1
        {
            let trace = ref cxt.traces[i]
            Swag.print("  originates at ", trace.fileName, ":", trace.lineStart, ":", trace.colStart, "\n")
        }

        Swag.print("\n")
    }

    // The panic entry captures before calling a user hook. Capturing from the hook itself stops at
    // the panic frame on Windows and loses the application caller, which made devmode reports no
    // more useful than release reports. A direct internal call still has a local fallback.
    var fallback: [64] maybe *void = cast(maybe *void, null)
    var trace = Swag.makeSlice(ref cxt.panicStack[0], cxt.panicStackCount)
    if not cxt.panicStackCount
    {
        let count = __captureStack(1, fallback)
        trace = Swag.makeSlice(ref fallback[0], count)
    }

    if __hasStackTraceSymbols(trace)
    {
        Swag.print("runtime trace\n")
        __logStackTrace(trace)
        Swag.print("\n")
    }

    cxt.panicStackCount = 0
}

// Stop the execution and panic
#[Swag.Safety(.All, false), Swag.NoReturn]
func panic(message: maybe string, loc: SourceCodeLocation)
{
    // Capture while the application caller is still immediately above this frame, and store it in
    // the process context so a hook compiled into another Swag module sees the same capture.
    let cxt        = Swag.getContext()
    let checkpoint = cxt.panicCatch ? cast(*PanicCatchFrame, cxt.panicCatch).valueBorrowCheckpoint : 0
    __valueBorrowReset(checkpoint)
    cxt.panicStackCount = __captureStack(0, cxt.panicStack)

    // A hook can report the panic, or transfer control out of it as the native test runner and
    // 'catchPanic' do. It cannot resume the caller: a panic reports a broken invariant, and the
    // code after it is written for a program that never gets there. A hook that returns hands
    // the panic back to the path below.
    if cxt.panic
    {
        cxt.panic(message, loc)
    }

    // Under the compiler, let it report the panic: it knows more about the code that raised it,
    // and it abandons the run instead of continuing it.
    if Swag.jit() or cxt.compilerRaise
    {
        __raiseException666(message, loc, .Panic)
        unreachable
    }

    __printPanicReport(message, loc)
    __exitError()
}

#[Swag.Safety(.All, false), Swag.NoReturn]
func safetyPanic(message: string, loc: SourceCodeLocation)
{
    // An explicit catch owns recovery in every mode. A script also runs its panic
    // hook before reporting if it has one, just as a native program does.
    let cxt = Swag.getContext()
    if not cxt.panicCatch and (Swag.jit() or (cxt.compilerRaise and not cxt.panic))
    {
        __valueBorrowReset()
        __raiseException666(message, loc, .Safety)
        unreachable
    }

    Swag.panic(message, loc)
}

// Returns the first `maxCount` bytes of `text`, or fewer: a cut never splits a UTF-8 sequence, it
// ends before the lead byte of a character that does not fit whole.
#[Swag.Safety(.All, false)]
private func __clipPanicText(text: maybe string, maxCount: u64)->string
{
    if not text
    {
        return ""
    }

    var count = Swag.min(text.count, maxCount)
    if count < text.count
    {
        while count and (text[count] & 0xC0) == 0x80
        {
            count -= 1
        }
    }

    return Swag.makeString(text.buffer, count)
}

// The text of a failure raised without a message of its own.
func __defaultPanicText(kind: ExceptionKind)->string
{
    switch kind
    {
    case .Assert: return "assertion does not hold"
    case .Safety: return "runtime safety contract does not hold"
    case .Check:  return "check does not hold"
    default:      return "runtime error"
    }
}

#[Swag.Safety(.All, false)]
private func __appendPanicText(cursor: [*] u8, text: string)->[*] u8
{
    Swag.memcpy(cursor, text.buffer, text.count)
    return cursor + text.count
}

#[Swag.Safety(.All, false)]
private func __appendPanicNumber(cursor: [*] u8, value: u64, signedValue: bool)->[*] u8
{
    return signedValue ? __itoa(cursor, cast #bit (s64, value)) : __utoa(cursor, value)
}

#[Swag.Safety(.All, false), Swag.NoReturn]
func __indexPanic(index: u64, length: u64, signedIndex: bool, loc: SourceCodeLocation)
{
    const prefix = "index "
    const middle = " is outside the collection of length "

    // Space for both full-width integers and the conversion helpers' terminator.
    var buffer:  [prefix.count + 20 + middle.count + 20 + 1] u8
    let message: [*] u8 = ref buffer[0]
    var cursor = __appendPanicText(message, prefix)
    cursor = __appendPanicNumber(cursor, index, signedIndex)
    cursor = __appendPanicText(cursor, middle)
    cursor = __utoa(cursor, length)
    Swag.safetyPanic(Swag.makeString(message, cast(u64, cursor - message)), loc)
}

// These bits describe the operands passed by the compiler's slice check.
#[Swag.EnumFlags]
private enum SlicePanicFlags: u8
{
    SignedStart  = 1
    SignedEnd    = 2
    InclusiveEnd = 4
    HasLength    = 8
}

#[Swag.Safety(.All, false), Swag.NoReturn]
func __sliceBoundsPanic(start, endExclusive, length: u64, flags: SlicePanicFlags, loc: SourceCodeLocation)
{
    let inclusive   = flags & .InclusiveEnd ? true : false
    let signedStart = flags & .SignedStart ? true : false
    let signedEnd   = flags & .SignedEnd ? true : false
    let hasLength   = flags & .HasLength ? true : false

    // Undo the same unsigned adjustment that formed the exclusive end, including wraparound.
    let end = inclusive ? endExclusive - 1 : endExclusive

    // Four full-width integers take at most 80 characters. The rest is fixed text.
    var buffer:  [192] u8
    let message: [*] u8 = ref buffer[0]
    var cursor = __appendPanicText(message, "slice ")
    cursor = __appendPanicNumber(cursor, start, signedStart)
    cursor = __appendPanicText(cursor, inclusive ? " to " : " until ")
    cursor = __appendPanicNumber(cursor, end, signedEnd)
    if inclusive
    {
        cursor = __appendPanicText(cursor, " (exclusive end ")
        cursor = __utoa(cursor, endExclusive)
        cursor = __appendPanicText(cursor, ")")
    }

    var reason: maybe string
    if signedStart and cast #bit (s64, start) < 0
    {
        reason = " has a negative start"
    }
    else if signedEnd and cast #bit (s64, end) < 0
    {
        reason = " has a negative end"
    }
    else if inclusive and endExclusive == 0
    {
        reason = " wraps its exclusive end"
    }
    else if start > endExclusive
    {
        reason = " starts after its exclusive end"
    }

    if reason
    {
        cursor = __appendPanicText(cursor, reason)
        if hasLength
        {
            cursor = __appendPanicText(cursor, " (source length ")
            cursor = __utoa(cursor, length)
            cursor = __appendPanicText(cursor, ")")
        }
    }
    else
    {
        cursor = __appendPanicText(cursor, " exceeds source length ")
        cursor = __utoa(cursor, length)
    }

    Swag.safetyPanic(Swag.makeString(message, cast(u64, cursor - message)), loc)
}

#[Swag.Safety(.All, false), Swag.NoReturn]
func __loopCountPanic(count: s64, loc: SourceCodeLocation)
{
    const prefix = "loop count "
    const suffix = " is negative"
    var buffer:  [prefix.count + 20 + suffix.count + 1] u8
    let message: [*] u8 = ref buffer[0]
    var cursor = __appendPanicText(message, prefix)
    cursor = __itoa(cursor, count)
    cursor = __appendPanicText(cursor, suffix)
    Swag.safetyPanic(Swag.makeString(message, cast(u64, cursor - message)), loc)
}

#[Swag.NoReturn]
func __panic(file: [*] const u8, line: u32, col: u32, message: maybe [*] const u8)
{
    var loc: SourceCodeLocation
    loc.fileName = Swag.makeString(file, cast(const cstring, file).count)
    loc.lineStart, loc.lineEnd = line
    loc.colStart, loc.colEnd   = col

    let msg = message ? Swag.makeString(message, cast(const cstring, message).count) : "panic"
    Swag.panic(msg, loc)
}

func __compilerError(file: [*] const u8, line: u32, col: u32, message: maybe [*] const u8)
{
    var loc: SourceCodeLocation
    loc.fileName = Swag.makeString(file, cast(const cstring, file).count)
    loc.lineStart, loc.lineEnd = line
    loc.colStart, loc.colEnd   = col

    let msg = message ? Swag.makeString(message, cast(const cstring, message).count) : "compiler error"
    Swag.compilerError(msg, loc)
}
