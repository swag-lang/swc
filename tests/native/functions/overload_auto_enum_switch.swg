#global private

// The overload names the enum of '.Value', even inside a switch over another enum that has a
// value of the same name. The two enums order their values differently, so taking the value of
// the wrong one is visible.
enum Channel
{
    Red
    Green
    Luminance
}

enum Rendition
{
    Composite
    Green
    Red
    Luminance
}

struct ChannelList!{T}
{
    items: [4] T
    count: u64
}

impl ChannelList
{
    mtd add(value: #fwd T)
    {
        .items[.count] = #fwd value
        .count         += 1
    }

    mtd add(values: [..] const T)
    {
        for value in values
        {
            .items[.count] = value
            .count         += 1
        }
    }
}

func shownChannels(rendition: Rendition)->ChannelList!{Channel}
{
    var result: #returntype
    switch #complete rendition
    {
    case .Composite: result.add([Channel.Luminance, .Red, .Green])
    case .Red:       result.add(.Red)
    case .Green:     result.add(.Green)
    case .Luminance: result.add(.Luminance)
    }

    return result
}

func channelOrText(channel: Channel, extra: Channel = .Green)->s32
{
    return cast(s32, channel) * 10 + cast(s32, extra)
}

func channelOrText(text: string)->s32 => 100 + cast(s32, text.count)

func lastChannel(channels: Channel...)->s32 => cast(s32, channels[channels.count - 1])
func lastChannel(text: string)->s32         => 100 + cast(s32, text.count)

func eitherEnum(channel: Channel)->s32     => cast(s32, channel)
func eitherEnum(rendition: Rendition)->s32 => 100 + cast(s32, rendition)

func genericOrText!{T}(value: T)->s32 => cast(s32, value)
func genericOrText(text: string)->s32 => 100 + cast(s32, text.count)

func forwarded(channel: #fwd Channel)->s32 => cast(s32, channel)

#test
{
    let red = shownChannels(.Red)
    Swag.require(red.count == 1)
    Swag.require(red.items[0] == .Red)
    Swag.require(shownChannels(.Green).items[0] == .Green)
    Swag.require(shownChannels(.Luminance).items[0] == .Luminance)
    Swag.require(shownChannels(.Composite).count == 3)
}

#test
{
    var visited   = 0
    let rendition = Rendition.Red
    switch rendition
    {
    case .Red:
        // Only one overload takes an enum, and it is not the enum of the switch.
        Swag.require(channelOrText(.Red) == 1)
        Swag.require(channelOrText(channel: .Red) == 1)
        Swag.require(channelOrText(.Luminance, .Red) == 20)
        Swag.require(lastChannel(.Green, .Luminance, .Red) == 0)
        Swag.require(forwarded(.Red) == 0)

        // An overload taking the enum of the switch is the better match.
        Swag.require(eitherEnum(.Red) == 102)
        Swag.require(eitherEnum(rendition: .Red) == 102)

        // No parameter names an enum, so the enum of the switch does.
        Swag.require(genericOrText(.Red) == 2)
        visited += 1

    default: break
    }

    Swag.require(visited == 1)
}

// Outside any enum scope, the element type of the variadic parameter names every value.
#test
{
    Swag.require(lastChannel(.Red) == 0)
    Swag.require(lastChannel(.Green, .Luminance) == 2)
}
