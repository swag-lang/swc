#global namespace MacroGenericLocalRelay

// The relays live in 'macro_generic_local_relay_relay.swg'.

#test
{
    // 2 * 1 + (2 * 1 + 2 * 5)
    Swag.require(macRelay(1) == 14)
    Swag.require(inlineRelay(1) == 14)
    Swag.require(genericRelay(1) == 14)
    Swag.require(genericRelay(cast(u8, 1)) == 14)
}
