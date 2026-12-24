#global private

namespace Primary
{
    interface IProbe {}
}

namespace Secondary
{
    interface IProbe {}
}

struct Probe {}
impl Primary.IProbe for Probe {}

#test
{
    let objectType = #typeof(Probe)
    let table      = Swag.tableOf(objectType, Primary.IProbe)
    Swag.require(table != null)
    Swag.require(Swag.tableOf(objectType, Secondary.IProbe) == null)
}
