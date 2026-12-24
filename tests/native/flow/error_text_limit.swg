#global private

// The state of an error holds 760 bytes of texts. A text that does not fit is cut at its last whole character, and never stays a
// view of the place where it was made. The analysis of a source that is not strict refuses a local text in an error, so
// 'textOf' hides where the text comes from.

const Room = 760_u64

struct TextError
{
    using base: Swag.BaseError
    text:       maybe string
    last:       maybe string
}

func fillText(into: [*] u8, count: u64, value: u8)
{
    for i in count
    {
        into[i] = value
    }
}

func textOf(address, count: u64)->string => Swag.makeString(cast([*] const u8, address), count)

#[Swag.NoInline]
func failsWithOne(count: u64) fail
{
    var bytes: [1000] u8
    fillText(ref bytes[0], count, 'a')
    fail TextError{text: textOf(cast(u64, ref bytes[0]), count)}
}

#[Swag.NoInline]
func failsWithTwo(first, second: u64) fail
{
    var left, right: [1000] u8
    fillText(ref left[0], first, 'a')
    fillText(ref right[0], second, 'b')
    fail TextError{text: textOf(cast(u64, ref left[0]), first), last: textOf(cast(u64, ref right[0]), second)}
}

// Puts `character` after `before` bytes.
#[Swag.NoInline]
func failsWithCharacter(before: u64, character: string) fail
{
    var bytes: [1000] u8
    fillText(ref bytes[0], 1000, 'a')
    for i in character.count
    {
        bytes[before + i] = character[i]
    }

    fail TextError{text: textOf(cast(u64, ref bytes[0]), 900)}
}

#[Swag.NoInline]
func failsWithoutCharacter() fail
{
    var bytes: [1000] u8
    fillText(ref bytes[0], 1000, 0x80)
    fail TextError{text: textOf(cast(u64, ref bytes[0]), 900)}
}

#[Swag.NoInline]
func failsWithAny(count: u64) fail
{
    var bytes: [1000] u8
    fillText(ref bytes[0], count, 'a')
    let error      = TextError{text: textOf(cast(u64, ref bytes[0]), count)}
    let boxed: any = error
    fail boxed
}

// Writes over what the functions above left.
#[Swag.NoInline]
func overwrite()->u8
{
    var bytes: [4000] u8
    fillText(ref bytes[0], 4000, 'z')
    return bytes[3999]
}

func isFilled(text: maybe string, count: u64, value: u8)->bool
{
    if text == null or text.count != count
    {
        return false
    }

    for i in count
    {
        if text[i] != value
        {
            return false
        }
    }

    return true
}

#test
{
    var seen = 0
    for count in [1_u64, Room - 1, Room, Room + 1, 1000]
    {
        catch failsWithOne(count) as e
        {
            Swag.require(overwrite() == 'z')
            Swag.require(isFilled((assume cast(TextError, e)).text, count < Room ? count : Room, 'a'))
            Swag.require((assume cast(TextError, e)).last == null)
            seen += 1
        }
    }

    Swag.require(seen == 5)
}

#test
{
    var seen = 0
    catch failsWithTwo(500, 500) as e
    {
        Swag.require(overwrite() == 'z')
        Swag.require(isFilled((assume cast(TextError, e)).text, 500, 'a'))
        Swag.require(isFilled((assume cast(TextError, e)).last, Room - 500, 'b'))
        seen += 1
    }

    // Nothing is left for the second one: it is empty, and not absent.
    catch failsWithTwo(1000, 3) as e
    {
        Swag.require(overwrite() == 'z')
        Swag.require(isFilled((assume cast(TextError, e)).text, Room, 'a'))
        Swag.require((assume cast(TextError, e)).last != null)
        Swag.require(isFilled((assume cast(TextError, e)).last, 0, 'b'))
        seen += 1
    }

    Swag.require(seen == 2)
}

#test
{
    var seen = 0
    for character in ["\u00E9", "\u20AC", "\U0001F600"]
    {
        // The last one fits, the others would lose their end.
        for missing in character.count
        {
            let before = Room - character.count + missing
            catch failsWithCharacter(before, character) as e
            {
                Swag.require(overwrite() == 'z')
                let text = (assume cast(TextError, e)).text orelse ""
                Swag.require(text.count == (missing == 0 ? Room : before))
                Swag.require(isFilled(Swag.makeString(text.buffer, before), before, 'a'))
                seen += 1
            }
        }
    }

    Swag.require(seen == 9)

    // This is not a text: it is cut at the byte.
    catch failsWithoutCharacter() as e
    {
        Swag.require(overwrite() == 'z')
        Swag.require(isFilled((assume cast(TextError, e)).text, Room, 0x80))
        seen += 1
    }

    Swag.require(seen == 10)
}

#test
{
    var saved, copied: Swag.Error
    discard catch failsWithTwo(600, 300) into saved
    copied = saved
    saved.reset()
    Swag.require(overwrite() == 'z')
    let error = assume cast(TextError, copied.value())
    Swag.require(isFilled(error.text, 600, 'a'))
    Swag.require(isFilled(error.last, Room - 600, 'b'))

    var seen: bool
    catch copied.raise() as e
    {
        copied.reset()
        Swag.require(overwrite() == 'z')
        Swag.require(isFilled((assume cast(TextError, e)).text, 600, 'a'))
        Swag.require(isFilled((assume cast(TextError, e)).last, Room - 600, 'b'))
        seen = true
    }

    Swag.require(seen)
}

// The same, with an error that a call captures itself, and with one that leaves as an 'any'.
#test
{
    var saved: Swag.Error
    catch failsWithAny(900) as e
    {
        saved.capture(e)
    }

    Swag.require(overwrite() == 'z')
    Swag.require(isFilled((assume cast(TextError, saved.value())).text, Room, 'a'))
    saved.capture(TextError{text: ""})
    Swag.require(isFilled((assume cast(TextError, saved.value())).text, 0, 'a'))
}
