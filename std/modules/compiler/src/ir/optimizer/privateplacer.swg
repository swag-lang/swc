#global #[Swag.StrictSafety]
#global internal

using Core

// Gives a stack variable to each `tls` variable that a device function reaches, once no call is left in it.
//
// Each invocation has its own copy, and only the function that the device starts can see it, so the rest of the plan
// treats it as any local variable. Another function is left alone: it shares these variables with its callers.
func placePrivate(module: *const IrModule, function: *IrFunction, index: u32)
    where ends function.slots
{
    var isEntry = false
    for ref shader in module.device.shaders where shader.function == index
    {
        isEntry = true
    }

    if not isEntry
    {
        return
    }

    var slots: Array!{u32}
    for ref inst in function.code where inst.op == .ResourceAddress and module.device.resources[inst.detail].kind == .Private
    {
        if slots.isEmpty()
        {
            reset(ref slots, module.device.resources.count, NoValue)
        }

        if slots[inst.detail] == NoValue
        {
            const Align = 16
            let layout = module.device.resources[inst.detail].layout
            slots[inst.detail] = function.addSlot(module.device.layouts[layout].size, Align)
            function.slots.backPtr().layout = layout
        }

        deref inst = {op: .SlotAddress, type: .I64, dst: inst.dst, a: slots[inst.detail], b: NoValue, position: inst.position}
    }
}
