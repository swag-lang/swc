#global namespace MacroGenericLocalRelay

// A second caller of the relays, sharing their generic instances with
// 'macro_generic_local_relay_use.swg'.

#test
{
    // 2 * 2 + (2 * 2 + 2 * 5)
    Swag.require(macRelay(2) == 18)
    Swag.require(inlineRelay(2) == 18)
    Swag.require(genericRelay(2) == 18)
    Swag.require(genericRelay(2.0) == 18)
    Swag.require(genericRelay(cast(u8, 2)) == 18)
}
