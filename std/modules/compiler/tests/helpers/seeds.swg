#global #[Swag.StrictSafety]
using Core

// Returns how many random programs a test tries.
//
// The module tests take `count`, which keeps them short. `SWAG_TEST_SEEDS=20` in the environment multiplies
// it by 20, for a long campaign after a change of a pass.
func seedCount(count: u64)->u64
{
    let times = Env.variable("SWAG_TEST_SEEDS")
    return times.isEmpty() ? count : count * (expect StrConv.parseU64(times.toString())).value
}
