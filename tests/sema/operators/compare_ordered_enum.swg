// Enums order by their storage, and the comparison leaves its operands as they were written, so an
// inline body can be cloned while it is still being analyzed.

enum OrderSigned: s8
{
    Low  = -100
    Zero = 0
    High = 100
}

enum OrderUnsigned: u8
{
    Small = 1
    Large = 200
}

enum OrderReal: f32
{
    Half = 0.5
    Two  = 2
}

alias OrderAlias = OrderSigned

struct OrderCounter
{
    hits: u32
}

impl OrderCounter
{
    mtd first()
    {
        .count(OrderSigned.Low)
        .count(OrderSigned.Zero)
    }

    #[Swag.Inline]
    mtd count(value: OrderSigned)
    {
        if value == OrderSigned.Low or (value >= OrderSigned.Zero and value <= OrderSigned.High)
        {
            .hits += 1
        }
    }

    mtd second()
    {
        .count(OrderSigned.High)
    }
}

#assert(OrderSigned.Low < OrderSigned.Zero)
#assert(OrderUnsigned.Large > OrderUnsigned.Small)
#assert(OrderReal.Half <= OrderReal.Two)
#assert((OrderSigned.High <=> OrderSigned.Low) == 1)

#[Swag.NoInline]
func isBefore(left, right: OrderSigned)->bool => left < right

#[Swag.NoInline]
func isBeforeAlias(left, right: OrderAlias)->bool => left < right

#[Swag.NoInline]
func isAfter(left, right: OrderUnsigned)->bool => left > right

#[Swag.NoInline]
func isAfterReal(left, right: OrderReal)->bool => left >= right

#[Swag.NoInline]
func order(left, right: OrderSigned)->s32 => left <=> right

#test
{
    Swag.require(isBefore(.Low, .High) and not isBefore(.High, .Low) and not isBefore(.Low, .Low))
    Swag.require(isBeforeAlias(.Low, .High) and not isBeforeAlias(.High, .Low))
    Swag.require(isAfter(.Large, .Small) and not isAfter(.Small, .Large))
    Swag.require(isAfterReal(.Two, .Half) and not isAfterReal(.Half, .Two))
    Swag.require(order(.Low, .High) == -1 and order(.High, .Low) == 1 and order(.Zero, .Zero) == 0)

    let values: [3] OrderSigned = [.Low, .Zero, .High]
    var below:  u32
    for ref value in values where deref value < OrderSigned.High
    {
        below += 1
    }

    Swag.require(below == 2)

    var counter: OrderCounter
    counter.first()
    counter.second()
    Swag.require(counter.hits == 3)
}
