#global private

using Swag, CoreTests

#[Swag.Safety(.BoundCheck, false)]
#test
{
    var evaluations = 0
    Debug.safetyBoundCheck(safetyCondition(ref evaluations, false), "disabled check")
    Swag.require(evaluations == 0)
}
