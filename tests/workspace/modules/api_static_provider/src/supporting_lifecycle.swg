#global public

private var g_SupportingDrops:  u32
private var g_SupportingCopies: u32
private var g_SupportingMoves:  u32

internal struct SupportingLifecyclePayload
{
    active: bool
}

internal impl SupportingLifecyclePayload
{
    private mtd opDrop()
    {
        if .active
        {
            .active = false
            g_SupportingDrops += 1
        }
    }

    private mtd opPostCopy()
    {
        if .active
        {
            g_SupportingCopies += 1
        }
    }

    private mtd opPostMove()
    {
        if .active
        {
            g_SupportingMoves += 1
        }
    }
}

struct SupportingLifecycleValue
{
    internal payload: SupportingLifecyclePayload
}

impl SupportingLifecycleValue
{
    mtd arm() { .payload.active = true }
    mtd const isArmed()->bool => .payload.active
}

func supportingLifecycleDrops()->u32 => g_SupportingDrops
func supportingLifecycleCopies()->u32 => g_SupportingCopies
func supportingLifecycleMoves()->u32 => g_SupportingMoves
