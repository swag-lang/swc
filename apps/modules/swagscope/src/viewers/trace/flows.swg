#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Trace

using Core

struct FlowConnection
{
    source, destination: u32 = NoIndex
}

struct FlowLink
{
    source, destination:        Location
    nextIncoming, nextOutgoing: u32 = NoIndex
}

private struct FlowNode
{
    location: Location
    incoming, outgoing: u32 = NoIndex
}

struct FlowIndex
{
    nodes: Array!{FlowNode}
    links: Array!{FlowLink}
}

struct FlowEndpoint
{
    link:        u32
    location:    Location
    available:   bool
    name, track: String
}

struct FlowReport
{
    selection: Location
    incoming, outgoing: Array!{FlowEndpoint}
    hasMore:   bool
}

private enum FlowDirection
{
    Incoming
    Outgoing
}

impl Document
{
    mtd indexFlows(connections: [..] const FlowConnection) fail
        where ends .flows.links
        where ends .flows.nodes
    {
        if not connections.count
        {
            return
        }

        // Resolve producer IDs after the final track and event sort.
        var nodes: HashTable!{u32, u32}
        for ref connection, index in connections
        {
            if not (index & 1023)
            {
                try checkCancelled()
            }

            if connection.source != NoIndex
            {
                nodes[connection.source] = NoIndex
            }

            if connection.destination != NoIndex
            {
                nodes[connection.destination] = NoIndex
            }
        }

        for ref track, trackIndex in .tracks
        {
            try checkCancelled()
            for ref event, index in track.events where event.flowNode != NoIndex
            {
                let key = event.flowNode
                event.flowNode = NoIndex
                if let node = nodes.tryFind(key)
                {
                    node.value     = cast(u32, .flows.nodes.count)
                    event.flowNode = node.value
                    .flows.nodes.add({location: {cast(u32, trackIndex), cast(u32, index)}})
                }
            }
        }

        for index in reversed(connections.count)
        {
            if not (index & 1023)
            {
                try checkCancelled()
            }

            let connection  = ref connections[index]
            let source      = nodes.getOrDefault(connection.source, NoIndex)
            let destination = nodes.getOrDefault(connection.destination, NoIndex)
            if source == NoIndex and destination == NoIndex
            {
                continue
            }

            var link: FlowLink
            let linkId = cast(u32, .flows.links.count)
            if source != NoIndex
            {
                let node = ref .flows.nodes[source]
                link.source       = node.location
                link.nextOutgoing = node.outgoing
                node.outgoing     = linkId
            }

            if destination != NoIndex
            {
                let node = ref .flows.nodes[destination]
                link.destination  = node.location
                link.nextIncoming = node.incoming
                node.incoming     = linkId
            }

            .flows.links.add(link)
        }
    }

    mtd const firstFlow(location: Location, outgoing: bool)->u32
    {
        if not .contains(location)
        {
            return NoIndex
        }

        let node = .event(location).flowNode
        if node >= .flows.nodes.count
        {
            return NoIndex
        }

        return outgoing ? .flows.nodes[node].outgoing : .flows.nodes[node].incoming
    }

    mtd const flowNeighbor(selection: Location, link: u32)->Location
    {
        if not .contains(selection) or link >= .flows.links.count
        {
            return {}
        }

        let connection = ref .flows.links[link]
        if selection.track == connection.source.track and selection.event == connection.source.event
        {
            return connection.destination
        }

        return selection.track == connection.destination.track and selection.event == connection.destination.event ?
               connection.source : Location{}
    }

    mtd const inspectFlows(selection: Location, limit = Swag.U64.Max)->FlowReport
    {
        var result: FlowReport = {selection: selection}
        for direction in [FlowDirection.Incoming, FlowDirection.Outgoing]
        {
            let outgoing = direction == .Outgoing
            let items    = outgoing ? ref result.outgoing : ref result.incoming
            var id       = .firstFlow(selection, outgoing)
            while id != NoIndex and items.count < limit
            {
                let link     = ref .flows.links[id]
                let location = outgoing ? link.destination : link.source
                var endpoint = FlowEndpoint{link: id, location: location, available: .contains(location)}
                if endpoint.available
                {
                    endpoint.name  = .eventName(location)
                    endpoint.track = .tracks[location.track].label
                }

                items.add(#move endpoint)
                id = outgoing ? link.nextOutgoing : link.nextIncoming
            }

            result.hasMore = result.hasMore or id != NoIndex
        }

        return result
    }
}
