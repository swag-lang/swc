#global private

func scopedHandlerFailure()->maybe any fail
{
    fail 7
}

func escapeHandlerError()->maybe any
{
    discard catch scopedHandlerFailure() as e { return e }     // swc-expected-error {{sanity_err_borrow_escape}}
    return null
}

func escapeExplicitOwner()->maybe any
{
    var owner: Swag.Error
    discard catch scopedHandlerFailure() into owner
    return owner.value()     // swc-expected-error {{sanity_err_borrow_escape}}
}

func overwriteExplicitOwner()
{
    var owner: Swag.Error
    discard catch scopedHandlerFailure() into owner
    let view = owner.value()
    discard catch scopedHandlerFailure() into owner     // swc-expected-error {{sanity_err_borrow_invalidated}}
    Swag.assert(view != null)
}

func readReplacedOwnerInFallback()
{
    var owner: Swag.Error
    discard catch scopedHandlerFailure() into owner
    let view   = owner.value()
    let result = catch scopedHandlerFailure() into owner orelse view     // swc-expected-error {{sanity_err_borrow_invalidated}}
    discard result
}

func readOwnerBeforeReplacement()
{
    var owner: Swag.Error
    discard catch scopedHandlerFailure() into owner
    let view = owner.value()
    catch
    {
        Swag.assert(view != null)
        fail 7
    } into owner
}

// A view of the owner itself stays valid when only its retained payload changes.
func keepOwnerObjectView()
{
    var owner: Swag.Error
    let object = Swag.makeAny(ref owner, #typeof(owner))
    discard catch scopedHandlerFailure() into owner
    Swag.assert(object is Swag.Error)
}
