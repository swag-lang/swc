namespace Swag
{
    // #########################################################
    // Process
    // #########################################################

    // Describes a loaded module.
    struct Module
    {
        public
        {
            name:  maybe string     // Name of the module
            types: maybe [..] const maybe *const TypeInfo     // All exported types
        }
    }

    // Describes the current process, as returned by [[Swag.processInfo]].
    struct ProcessInfo
    {
        public
        {
            modules:   maybe [..] const Module     // Every loaded module
            args:      maybe string     // The legacy process command line, when supplied by the host.
            arguments: maybe [..] const string     // Host-supplied argument values, including the executable name; used by [[Swag.args]] without parsing.
        }
    }

    // #########################################################
    // Allocators
    // #########################################################

    // Carries the operands of one [[IAllocator]] operation.
    //
    // The operation itself is the method being called; the request only transports its
    // operands and the tracking metadata.
    //
    // For [[IAllocator.alloc]]:
    // - 'size' must be the size in bytes to allocate
    // - 'alignment' must be the alignment constraint in bytes (or 0)
    // - 'address' will be the returned allocated memory address
    //
    // For [[IAllocator.free]]:
    // - 'size' must be the original allocated size in bytes of 'address'
    // - 'address' must be the memory address to release
    //
    // For [[IAllocator.realloc]]:
    // - 'size' must be the new size in bytes
    // - 'oldSize' must be the original allocated size in bytes of 'address'
    // - 'address' must be the memory address to reallocate, and receives the new one
    //
    // See [[IAllocator]]
    struct AllocatorRequest
    {
        public
        {
            callerLoc: SourceCodeLocation     // Location of the caller, to help track leaks; optional
            hint:      maybe string           // Message to help track leaks; optional
            address:   maybe *void            // Address to operate on, or the address returned
            size:      u64                    // Size requested or operated on, in bytes
            oldSize:   u64                    // Previous size of a reallocated block, in bytes
            alignment: u32                    // Alignment constraint in bytes, or 0
        }
    }

    // Allocates, reallocates, and frees memory.
    //
    // Every operation is a distinct method so the semantics are structural: the compiler's
    // static lifetime analysis and the reader both know what a call does without inspecting
    // the request.
    interface IAllocator
    {
        // Allocates a block of memory and stores its address in 'request.address'.
        mtd alloc(request: *AllocatorRequest)

        // Resizes a block allocated by this allocator, possibly moving it.
        //
        // On failure, 'request.address' is null and the original block remains allocated.
        // Keep its address before calling so it can still be freed or reused.
        mtd realloc(request: *AllocatorRequest)

        // Frees a block allocated by this allocator.
        //
        // The state of an allocator is no effect of a function, so that an 'opDrop' that frees a block can say 'never writes'.
        mtd free(request: *AllocatorRequest)
            where ends request.address
            where never writes

        // Frees every block allocated with this allocator at once.
        //
        // An allocator that cannot release its blocks together keeps this default, which frees
        // nothing: each block stays allocated until it is freed on its own.
        mtd freeAll(_: *AllocatorRequest) {}

        // Asserts that 'request.address' is a block this allocator currently owns.
        //
        // An allocator that does not track its blocks keeps this default, which checks nothing.
        mtd assertAllocated(_: *AllocatorRequest)
            where never writes {}

        // Gives back the memory kept to serve the calling thread faster, and returns whether none is left.
        //
        // The scheduler calls it on a worker about to sleep; 'idle' tells that the worker found no work
        // for a while. An allocator that keeps nothing per thread keeps this default.
        mtd restThread(_: bool)->bool { return true }
    }

    // A linear allocator that acquires its buffer on first use and releases all blocks at once.
    //
    // Its bookkeeping is readable everywhere and written only by its own operations.
    struct ScratchAllocator
    {
        public readonly
        {
            allocator: maybe IAllocator     // Where the buffer and the blocks that do not fit come from
            block:     maybe [*] u8         // The buffer, once acquired
            capacity:  u64                  // Size of the buffer, in bytes
            used:      u64                  // Bytes of the buffer in use
            maxUsed:   u64                  // Most bytes of the buffer ever in use
            firstLeak: maybe *void          // First block that did not fit in the buffer
            totalLeak: u64                  // Bytes held by the blocks that did not fit
            maxLeak:   u64                  // Most bytes ever held by the blocks that did not fit
        }

        // An internal owner can retain the backing storage beyond this allocator's release.
        releaseOwner: maybe *void
        releaseHook:  maybe func(*ScratchAllocator)
    }

    // #########################################################
    // Context
    // #########################################################

    // What raised an exception.
    enum ExceptionKind
    {
        Panic
        Error
        Warning
        Assert
        Safety
        Check     // A failed 'Swag.check', which lets the running test go on
    }

    const MaxTraces = 32     // Maximum error traces

    // The base of every error raised with 'fail'.
    struct BaseError
    {
        public message: maybe string
    }

    // An error reported by the operating system, with its native error code.
    struct SystemError
    {
        public
        {
            using base: Swag.BaseError
            errorID:    u64     // The host's own error code: 'GetLastError' on Windows
        }
    }

    // One level of the error stack of a [[Context]].
    struct ErrorValue
    {
        public value: maybe any     // Error value (or null)

        record: maybe *ErrorRecord     // Owner of the dynamically typed payload.

        // What the error stack must restore when this entry is popped. The runtime writes it
        // when an error is pushed and reads it back on 'catch'.
        reserved:           u32
        pushTraceIndex:     u32     // Stack-trace depth at the push.
        pushHasError:       u32     // Whether an error was already pending at the push.
        padding:            u32
        pushCurError:       maybe any            // Current handled error at the push.
        pushErrorAllocator: ScratchAllocator     // Parent message storage while this frame runs.
    }

    // Number of error stack levels a [[Context]] holds itself. Handlers seldom nest deeper, so
    // ordinary code never allocates for its error stack.
    #[NoDoc]
    const ErrorInlineCount = 4_u32

    // Number of error stack levels a block of a [[Context]] holds above its own.
    #[NoDoc]
    const ErrorBlockCount = 16_u32

    // A block of the error stack of a [[Context]], above the levels the context holds itself.
    //
    // The stack grows a block at a time as handlers nest, so its depth has no fixed limit.
    // A block never moves once allocated: a context copied for the length of a scope shares the
    // blocks of the context it was copied from, and only uses the levels above the ones in use.
    #[NoDoc]
    struct ErrorBlock
    {
        next:      maybe *ErrorBlock
        allocator: IAllocator     // Where the block comes from, and goes back to.
        values:    [ErrorBlockCount] ErrorValue
    }

    // Per-thread state, as returned by [[Swag.getContext]].
    //
    // 'Runtime::Context' in the compiler mirrors this layout and reaches the fields by offset:
    // a field is added, removed, or moved in both at once.
    struct Context
    {
        public
        {
            allocator:        maybe IAllocator     // The current allocator interface
            tempAllocator:    ScratchAllocator     // A temporary allocator for the user
            errorAllocator:   ScratchAllocator     // Copied error messages for the current handled operation
            runtimeFlags:     RuntimeFlags         // As initialized by the runtime
            defaultAllocator: maybe IAllocator     // The default allocator, to restore after a temporary change of 'allocator'
            user0:            u64                  // For user usage
            user1:            u64                  // For user usage
            user2:            u64                  // For user usage
            user3:            u64                  // For user usage
        }

        traces:          [MaxTraces] SourceCodeLocation     // Stack trace, in case of errors
        errorLevels:     [ErrorInlineCount] ErrorValue      // The first levels of the error stack
        errorBlocks:     maybe *ErrorBlock                  // The levels above them, allocated on first use
        exceptionLoc:    SourceCodeLocation                 // When an exception is raised, this is the code location
        exceptionParams: [4] maybe *const void              // When an exception is raised, these are its parameters

        public panic: maybe func(maybe string, SourceCodeLocation)     // A function to call if there's a panic

        curError:            maybe any                // The current raised error
        errorIndex:          u32                      // Number of error stack levels in use
        traceIndex:          u32                      // Number of traces in the array
        hasError:            u32                      // Nonzero while an error is raised
        background:          bool                     // The work running on this context is background work, and so is what it submits
        errorCaptures:       maybe *ErrorCapture      // Live lexical owners of caught errors
        runtimeTlsIdPlusOne: u64                      // Process TLS slot shared by dynamically loaded Swag modules
        panicStack:          [64] maybe *void         // Native call stack captured before entering a panic hook
        panicStackCount:     u32                      // Number of valid addresses in 'panicStack'
        panicCatch:          maybe *void              // Innermost 'catchPanic' running on this context
        cancelScope:         maybe *CancelScope       // Cancellation state of the work running on this context
        testCheck:           maybe func(maybe string, SourceCodeLocation)->bool     // Native test verdict handler shared across imported runtimes
        compilerRaise:       maybe func(*Context)     // Compiler-owned diagnostic transport; null in a native process
    }

    // Represent a part of a source code file.
    //
    // This is typically what will be returned by '#curlocation' or '#callerlocation'.
    struct SourceCodeLocation
    {
        public
        {
            fileName:  maybe string     // Full path name of the source file
            funcName:  maybe string     // Name of the function
            lineStart: u32              // Start line, counted from 1
            colStart:  u32              // Start column, counted from 1
            lineEnd:   u32              // End line
            colEnd:    u32              // End column
        }
    }
}
