#global #[Swag.StrictSafety]
#global public

using Core

#[Swag.ConstExpr]
func signalParameterType!{F}(index: u64)->typeinfo
{
    return cast(typeinfo, unwrap (#typeof(F).parameters)![index].pointedType)
}

#[Swag.ConstExpr]
private func signalParameterCount!{F}()->u64
{
    let parameters = #typeof(F).parameters
    return parameters ? parameters!.count : 0
}

// Returns the argument at `Index`, cast to the type the callback type `F` declares there.
#[Swag.Inline]
private func signalArgument!{F, Index: u64}(params: ...)->#decltype(signalParameterType!{F}(Index))
{
    return assume cast(#decltype(signalParameterType!{F}(Index)), params[Index])
}

// Ordered collection of callbacks that can be suspended as a nested scope.
//
// A callback connected through `owner.signal` receives `owner` with its own type, so a handler
// of a derived widget reads its fields without a cast. The owner emits with itself as the
// first argument.
#[Swag.Signal]
struct SigArray!{T}
{
    callbacks:    Array!{T}     // Registered callbacks in invocation order.
    suspendDepth: u32           // Number of unmatched `disable` calls.
}

impl SigArray
{
    // Registers a callback through the `+=` operator.
    mtd opAssign!{op: Swag.Operator}(fn: T)
        where .callbacks keeps fn
        where ends .callbacks.buffer
    {
        #assert(op == .AddAssign)
        .add(fn)
    }

    // Registers a callback at the end of the invocation order.
    //
    // The signal keeps the callback until it is cleared or released. Any resources the callback
    // borrows must remain alive while it is registered.
    mtd add(fn: T)
        where .callbacks keeps fn
        where ends .callbacks.buffer
    {
        .callbacks.add(fn)
    }

    // Suspends callback invocation until every nested disable is matched by `enable`.
    mtd disable()
    {
        .suspendDepth += 1
    }

    // Ends one nested callback suspension.
    mtd enable()
    {
        Swag.assert(.suspendDepth > 0, "signal is not disabled")
        .suspendDepth -= 1
    }

    // Returns the number of registered callbacks.
    mtd const count()->u64 => .callbacks.count

    // Reports whether no callback is registered.
    mtd const isEmpty()->bool => .callbacks.isEmpty()

    // Reports whether callback invocation is currently suspended.
    mtd const isDisabled()->bool => .suspendDepth != 0

    // Removes every callback and restores the enabled state.
    mtd clear()
        where ends me
        where drops T
    {
        deref me = {}
    }

    // Invokes all registered callbacks in registration order unless disabled.
    //
    // `params` must match the parameters of `T`, which can declare at most four. A callback can
    // change the registered ones: those it adds wait for the next call, and once it clears them
    // no other runs.
    mtd call(params: ...)
    {
        if .suspendDepth
        {
            return
        }

        // The arguments are forwarded by position, so their count must match the signature.
        const ParameterCount = signalParameterCount!{T}()
        Swag.assert(params.count == ParameterCount)

        for index in .callbacks.count
        {
            if index >= .callbacks.count
            {
                break
            }

            let fn = .callbacks[index]
            #static if ParameterCount == 0
            {
                fn()
            }
            else if ParameterCount == 1
            {
                fn(signalArgument!{T, 0}(params))
            }
            else if ParameterCount == 2
            {
                fn(signalArgument!{T, 0}(params), signalArgument!{T, 1}(params))
            }
            else if ParameterCount == 3
            {
                fn(signalArgument!{T, 0}(params), signalArgument!{T, 1}(params), signalArgument!{T, 2}(params))
            }
            else if ParameterCount == 4
            {
                fn(signalArgument!{T, 0}(params),
                   signalArgument!{T, 1}(params),
                   signalArgument!{T, 2}(params),
                   signalArgument!{T, 3}(params))
            }
            else
            {
                #error("a signal callback takes at most four parameters")
            }
        }
    }
}
