compress/gzip has two strict blockers: Array.add ending a source slice from a distinct compressed output, and a ScratchAllocator interface lifetime not proven by Memory.withAllocator. Marker removed.
