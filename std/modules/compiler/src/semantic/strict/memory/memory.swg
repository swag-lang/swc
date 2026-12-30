#global internal
#global namespace Semantic

using Core

// Checks owners, views and what ends them, as `docs/design/safety` says in "Storage and views".
//
// The first walk of the code finds the places that each address can lead to, and what each instruction ends. The second one
// follows which addresses are still good, from block to block. What a call does comes from its signature only.

// Names what an event does to a place.
enum MemoryEventKind: u8
{
    Ends       // A call says that it ends the content
    Drops      // The value itself ends, with its content
    Moves      // The value goes elsewhere
    Leaves     // The block of a variable ends
    Class      // Every object of a type can end, or a field of each one
}

// Holds a part of a region.
struct MemoryPlace
{
    region: u32    = NoValue
    first:  u64
    size:   u64    = WholeSize
    type:   TypeId = Native.Invalid     // Of what is there, or `Invalid`
    base:   u32    = NoValue            // Value that led to it
    isHeld: bool                        // Only what it shows matters: the place itself is a copy
    isValue: bool                       // A clause names it for what its addresses show too, as [[Compiler.Semantic.isGenericValue]]
    flags:  RegionFlags                 // Of the parameter or the variable of the module that a clause names, or `Zero`
    root:   u32                         // Its number
    holder: u32    = NoValue            // Region of the address that leads to it, when it is behind a field
    from:   u64                         // Where this address is
    bytes:  TypeId = Native.Invalid     // Of what a callee gives there as bytes, or `Invalid`
    indexedFirst: u64                    // Start of a bounded array argument, for checking a clause that covers all of it
    indexedSize:  u64                    // Size of this span, zero when none is known
}

// Holds something that ends a place.
struct MemoryEvent
{
    at:          u32     // Index of the instruction
    kind:        MemoryEventKind
    place:       MemoryPlace
    isHidden:    bool                   // A call that can come back to the module does it, to storage that no signature shows
    isStorage:   bool                   // The place itself ends too, and not only what it owns
    isGlobal:    bool                   // The signature of the function called names this place from a variable of the module
    isEntry:     bool                   // Before the instruction, and not after it
    isGiven:     bool                   // The caller of the function does not see it: a value that goes away at its end
    callee:      u32    = NoValue       // Function of the program that does it
    param:       u32    = NoValue       // Its parameter that the place is a part of
    origin:      StrictOrigin           // Its only parameter that leads to the class that it ends, for the check of the clauses
    wayFirst:    u64    = AnyOffset     // Field of this parameter that shows the place, when it only shows it
    waySize:     u64
    wayBase:     u32    = NoValue       // Value that has this field
    wayRegion:   u32    = NoValue
    wayAt:       u64    = AnyOffset     // Where in this region
    given:       u32    = NoValue       // Parameter of the called function that receives the closure that does it
    closure:     u32    = NoValue       // Region that has the closure that does it
    closureAt:   u64                    // Where in this region
    capture:     u64    = AnyOffset     // The capture that it ends a part of, as an offset in what the closure captured
    captureSize: u64
    isCase:      bool                        // An assignment gives a union another case
    isStay:      bool                        // A move after which the object still owns the value: see `readStay`
    stayIn:      u32 = NoValue               // Variable that has it until then, or `NoValue` from an element to another one
    isUnknown:   bool                        // The code that runs is not known, only what it captured
    drops:       TypeId = Native.Invalid     // Only what the values of this type own ends, and not where they are
    hasItems:    bool                        // The objects of a list that owns them end too
    isDeleted:   bool                        // It is one object, that the call releases
    released:    TypeId = Native.Invalid     // The interface of this object, when one of its methods releases it
    isList:      bool                        // The call says that it ends the objects of such a list
    hasLost:     bool                        // It ends a view that the callers can prove apart from it
    isWholeList: bool                        // The value that ends is more than such a list
    effect:      u32    = NoValue            // Region of the value whose end does it, beside what this value owns
    effectType:  TypeId = Native.Invalid     // Type of this value
    object:      u32    = NoValue            // Region of the object that the place is a part of, when the function called renews its views of itself
    objectFirst: u64                         // Where in this region
    objectSize:  u64
    name:        NameId     // Variable that ends, or zero
    firstRegion: u32        // First of the regions that it ends, in [[Compiler.Semantic.MemoryChecker.ended]]
    regionCount: u32
    firstPart:   u32     // The same for the regions that also stand for a part of themselves
    partCount:   u32
    firstInner:  u32     // The same for the addresses of the values of a case, in [[Compiler.Semantic.MemoryFlow.inner]]
    innerCount:  u32
    firstCase:   u32     // The same for the parts with a union that a call ends in hidden storage, in [[Compiler.Semantic.MemoryChecker.heldCases]]
    caseCount:   u32
    madeAt:      u32    = NoValue            // Call that made the object that the place is in, when nothing was put in it since
    guarded:     TypeId = Native.Invalid     // Type of the field that ends too, wherever the struct with it is
}

// Holds the region of a variable of the program.
struct KnownGlobal
{
    symbol: SymbolId
    region: u32
}

// Holds a region that stands for an object and for what a call found inside it.
struct FoundPart
{
    region: u32
    type:   TypeId     // Of the content that ends
}

// Holds a view that goes to a place.
struct MemoryStore
{
    at:     u32
    target: MemoryPlace     // Where it goes
    source: u32             // Region that it shows
    first:  u64             // Which part of it
    size:   u64
    callee: u32 = NoValue
    base:   u32 = NoValue     // Value that led to what it shows
    given:  u32 = NoValue     // Value of the only argument that the callee keeps, when a call does it
    type:   TypeId            // What the address there says that it shows, when this is known
    behind: BehindMade = .Nothing     // Whether the function made an object between the place and what it shows
    maker:  TypeId            // Type of this object
    named:  u64 = Swag.U64.Max     // Origin of the object that a callee keeps, when a clause names one and not something behind it
    wordRegion: u32 = NoValue     // Region of the word that a callee writes, when the place is around it
    wordFirst:  u64               // Where this word is
    isOfGlobal: bool              // A callee keeps a view of a variable of the program there
    isCallResult: bool            // A call writes the result in place
}

// Identifies a local loan already reported before the same bytes were copied to the result again.
struct ResultEscape
{
    at:    u32
    flags: RegionFlags
    index: u32
    first: u64
    size:  u64
    word:  u64     // Offset of the address in the result
}

// Tells how an object that the function made is between a place and a view.
enum BehindMade: u8
{
    Nothing
    One         // The place shows the object, and the object has or owns the view
    Several     // Another object shows it too, or its type is not known
}

// Holds a view that goes with an object that the function made.
struct CarriedView
{
    region: u32
    first:  u64
    behind: BehindMade
}

// Holds the views that go with one object.
struct CarriedWalk
{
    start: u32
    first: u64
    count: u64
}

// Holds an object that a place which keeps something shows.
struct ShownObject
{
    region: u32
    first:  u64
    type:   TypeId
}

// Holds a pointer that goes in a list or in a field that owns its objects.
struct MemoryItem
{
    at:     u32
    value:  IrValue           // The pointer, or `NoValue` for several ones
    region: u32 = NoValue     // Place of the pointer, when only this one tells whether it is in such a list
    type:   TypeId            // Type of the object that the owner releases, or `Invalid`
}

// Holds a closure that a place has.
struct MemoryClosure
{
    region: u32
    first:  u64     // Where its code is in this region
}

// Holds a closure that a call put behind an address.
struct KeptClosure
{
    shown:   u32     // Region of this address
    first:   u64     // Where in this region
    closure: MemoryClosure
    at:      u32     // Call that put it there
}

// Holds a value that goes in an object, which it can have inside.
struct MemoryCircle
{
    at:     u32
    target: MemoryPlace
    type:   TypeId     // Of the value
}

// Holds a value whose end runs the one of a type.
struct MemoryDrop
{
    at:   u32
    type: TypeId
}

// Tells where a part of a region comes from.
struct MemoryRoot
{
    flags:  RegionFlags
    index:  u32     // Slot, parameter or global
    first:  u64     // Which part of what the root is
    size:   u64
    region: u32     // The region of the root
    shown:  u32 = NoValue     // Region that something else shows on the way, the last one before the place
    hops:   u32     // Regions between this one and the root
    far:    u32     // Links from the place that is asked
    from:   u64     // Which part of it
    length: u64
}

// Tells what a search of where a place comes from has to find.
enum ClimbGoal: u8
{
    All
    Outside     // The first variable or parameter that the caller knows too
    Own         // The first variable or parameter of the function itself, the views being left out
}

// Work that a function can ask for: the time of the checker follows its size. The largest function of the workspaces needs 9 million,
// and all of it takes less than a second.
private const MinSteps = 16_000_000_u64
private const StepsPerInstruction = 1_000_u64

// Checks owners, views and what ends them. It reuses its memory from one function to the next.
struct MemoryChecker
{
    program:    maybe *const Program
    signatures: maybe *const StrictSignatures
    code:       maybe *const IrFunction
    marks:      maybe *const KeptMarks
    effects:    maybe *const ThreadEffects
    info:       maybe *const FunctionInfo
    index:      u32
    findings:   maybe *Array!{StrictFinding}
    types:      MemoryTypes
    graph:      RegionGraph

    hasChoices:   bool            // A value of the function shows one of several places
    changedAt:    Array!{u32}     // By value: the last instruction that told more of what it leads to
    regionOf:     Array!{u32}     // By value: what it leads to, or `NoValue` for a number
    shiftOf:      Array!{u64}
    baseOf:       Array!{u32}        // By value: the one that it was made from
    pairOf:       Array!{u32}        // By value: the address that it is the count of, or `NoValue`
    writes:       Array!{u32}        // By value: number of instructions that write it
    returnOnly:   Array!{bool}       // By value: only a return reads it, once this has been asked
    constants:    Array!{u64}        // By value: its bits, or `AnyOffset`
    indexFrom:    Array!{u64}        // By address that an index moved before the place of the array was added: where it starts, or `AnyOffset`
    scales:       Array!{u64}        // By value: a number that it is a multiple of, or one
    typeOf:       Array!{TypeId}     // By value: type of the variable in this register, or `Invalid`
    nameOf:       Array!{NameId}     // By value: its variable, or zero
    slotRegion:   Array!{u32}
    slotName:     Array!{NameId}
    paramPlace:   Array!{MemoryPlace}     // By number of the parameter
    result:       u32     // Region of the result, or `NoValue`
    error:        u32     // Region of the error, or `NoValue`
    globals:      MarkTable
    globalList:   Array!{KnownGlobal}     // The variables that `globals` has
    loose:        MarkTable
    givenItems:   Array!{GivenItem}
    newObjects:   Array!{NewObject}     // In the order of the calls, then only those whose objects nothing else can be
    many:         MarkTable     // By what a list of places is: the region that is any of them
    events:       Array!{MemoryEvent}
    stores:       Array!{MemoryStore}
    items:         Array!{MemoryItem}
    gives:         Array!{u32}     // Calls that give an object to their caller
    origins:       Array!{u32}     // Those that a pointer comes from, and the reads of a field that owns its object
    releasedItems: Array!{u32}     // Regions of the objects of a list that the event under study ends
    firstGuess:    u64            // Start in the queue of the objects that end only because the ended type may own them
    lastGuess:     u64            // End of these objects
    judged:       MarkTable               // Stores already judged, by what they do
    moved:        Array!{MemoryPlace}     // Places whose value went elsewhere
    moveAts:      Array!{u32}             // Instruction that moves each one
    movedPlain:   Array!{bool}            // Beside each one: nothing that it owned is lost with it
    stales:       Array!{MemoryPlace}     // Places that a relocation left with the bytes of what another value now owns
    staleAts:     Array!{u32}             // Instruction that relocates each one
    ownViews:     Array!{OwnView}
    chain:        Array!{u32}           // Regions that have the one under judgment as a part, itself first
    selfStores:   Array!{SelfStore}     // Of all the functions of the source
    laterObjects: Array!{u32}           // Object of each end that a method can do later
    laterGiven: RegionVisits     // Regions of the variables that a call takes, or copies in what it keeps or returns
    heldTypes:    Array!{TypeId}        // Types of the objects that a region stands for
    shownBy:      Array!{u64}           // Fields of an object that show the region under judgment
    selfKnown:    MarkTable             // Stores that were looked at for them
    selfAccepted: MarkTable             // Those that give an object a view of itself, in the source of its type
    relied:       Array!{SelfPlace}     // Fields that the functions of the source take as showing nothing of their object
    reliedKnown:  MarkTable             // These
    selfTypes:    MarkTable             // By type: 1 when one of its objects can have a view of itself that a call gave it
    selfFacts:    MarkTable             // By type and offset: what the address can show, once the function asked
    sources:      RegionVisits          // The regions that are perhaps the one that a store writes, or a part of it
    hiddenShown:  Array!{SelfPlace}     // Fields whose storage the functions of the source show to others
    shownKnown:   MarkTable             // These
    partsShown:   Array!{u32}           // By place of a list in `partHiders`: how many of its first fields are in these
    hiddenRelied: Array!{SelfPlace}     // Fields that the functions of the source take as hidden
    hiddenKnown:  MarkTable             // These
    hiddenSilent: Array!{SilentEnd}     // Fields whose storage they end without saying it
    hiders:       Array!{SelfPlace}     // Fields that hide what the event under judgment ends
    hiddenWays:   Array!{HiddenWay}     // Parts that a search of the hidden fields still has to follow
    hiddenVisits: RegionVisits          // Links or regions that this search met
    near:         NearHiders            // Those around each region
    heldAt:       MarkTable             // By part of an object: its place among the held ones
    heldLinks:    Array!{HeldLink}      // Views in these parts
    heldRegion:   u32                   // The view under judgment
    heldLink:     u32                   // Its link, or `NoValue`
    heldCases:    Array!{MemoryPlace}   // The parts that have a union, by event that ends them
    foundBy:      RegionVisits          // Regions that the call under judgment can find
    isAllFound:   bool                  // It can find any region
    isOwnFound:   bool                  // It only finds what belongs to the function
    partsNoted:   MarkTable             // Parts whose hidden fields were noted
    partsKnown:   MarkTable             // By type and part: the fields that can hide what it owns, in the next list. Both stay
    partHiders:   Array!{SelfPlace}
    casts:        Array!{CastPlace}     // Those of an `any` whose place is not known when the call is read
    wholes:       Array!{u32}     // Regions of the whole structs that a cast found from one of their parts
    tolds:        Array!{MemoryPlace}   // Places given to the functions of the module that say what they do
    toldAt:       MarkTable             // Their numbers
    isTelling:    bool                  // The call that is read is to such a function
    ownersFound:  MarkTable             // By type of an object: whether a call can reach one
    keepsLocks:   bool                  // Who receives the view whose storage is noted ends nothing of what a lock guards
    shownFrom:    MarkTable             // Regions, with what owns each one, from which a search noted what the function shows
    shownAround:  MarkTable             // By type of the view and owner: the walk that noted the objects around the regions, by its place in the next list
    aroundSeen:   Array!{u64}           // Regions that each walk met, one bit for each
    regionHides:  Array!{HiddenInside}  // By region
    hiddenInside: Array!{HiddenInside}  // By type: whether one of its fields can hide something
    fieldsShown:  MarkTable             // Parts of a type whose fields the source shows, by type of the view
    hooksOfType:  MarkTable             // By type: its functions that another module can run, in the next list. This and the next ones stay
    hooksFound:   Array!{u32}
    codeOfType:   MarkTable             // By type: whether it can lead to code
    goalsEnded:   MarkTable             // By hidden field and type of a view: whether a function ends from it what the view shows
    contentLed:   MarkTable             // By type and type of what owns: whether the addresses of the first lead to what the second owns
    pathEnded:    Array!{TypeId}        // Types of the objects that have the place of the event looked at inside
    apart:        Array!{ApartPlace}    // Places that the clauses `apart from` of the function name
    isOneApart:   bool                  // These clauses are all about one object and the same parameters
    joining:      Joining               // Whether the function can join such a place with what it is apart from
    joiningOf:    MarkTable             // By parameter: the same, when the function relies on its callers
    isAssuming:   bool                  // The function is judged as if its parameters were apart from each other
    canAssume:    bool                  // An error is about a view that this would keep
    hasLost:      bool                  // An event ends such a view
    canSay:       bool                  // The callers can learn what the function relies on
    assumed:      Array!{u64}           // What the function relied on: a parameter that something ends in, and one that is apart from it
    fromParams:   Array!{u32}           // Parameters that the last origin asked came from
    fromList:     Array!{u32}           // Regions that lead to the one whose origin is asked
    fromSeen:     RegionVisits          // These
    outList:      Array!{u32}           // Regions that a view stored in a place of the callers leads to
    outSeen:      RegionVisits          // These
    typesGive:    MarkTable             // By type and type of an object: whether the first one leads to the second one
    globalsGive:  MarkTable             // By type of an object: whether a variable of the program leads to one
    typeWays:     Array!{TypeId}        // Types that a search still has to follow
    typeVisits:   RegionVisits          // Types that this search met
    silentKnown:  MarkTable             // These
    hiddenHeld:   Array!{u64}           // The fields that can hide what they have a view of, in `partHiders`. They take them as ended by no function silently
    silentFindings: Array!{SilentFinding}   // What the functions of the source owe if some fields are shown
    silentHiders: Array!{SelfPlace}     // These fields
    endHiders:    Array!{SelfPlace}     // Fields that can hide what an event ends
    hidersMet:    MarkTable             // These, and the parts that have them
    numbered:     Array!{u32}           // Hidden fields around a link, while they are found
    heldCallees:  Array!{u32}           // What the calls run that can end them, or `NoValue` for code that nothing tells
    heldParts:    Array!{HeldPart}      // Where these views are, when not every object around them is known
    heldGoals:    Array!{TypeId}        // Types of what they show there, when no type tells the place
    goalsNoted:   MarkTable             // The ones of this function
    farAsked:     MarkTable             // By type or part: the types whose objects end it, in the next list plus one, or zero
    farEnds:      Array!{NearRange}
    farOwners:    Array!{TypeId}
    quiet:        QuietCalls
    codeSearch:   CodeSearch
    calleesFind:  MarkTable             // By function and type: whether a call of this function can find such an object
    isFar:        bool                  // The same, for the view under judgment
    hasSilentEnd: bool                  // The function ends hidden storage itself, and says it to nobody
    moduleCalls:  Array!{u32}           // Calls that can run a function of the module that no clause tells
    leaves:       u64                   // Parameters whose objects can keep a view that ended, one bit for each
    blockViews:   u64                   // Parameters where an element can receive a view of a block that the object owns
    indexed:      Array!{IrValue}       // Addresses that a number moved, which no longer tell which element they show
    ended:        Array!{u32}
    foundParts:   Array!{FoundPart}
    firstFound:   u32     // First of `foundParts` for the event that is read
    isEnd:        Array!{bool}     // By instruction: it runs what a value does at its end
    isTrusted:    Array!{bool}     // By instruction

    // What the signature of the function lets it do.
    allowed:      Array!{MemoryPlace}
    allowedPlace: Array!{StrictPlace}     // As the clause says each one
    classes:      Array!{StrictPlace}
    isJudging:    bool                     // A place that the clauses name is no way out
    facts:        Array!{StrictFact}       // What a function without clause does
    kept:         Array!{KeptClosure}      // Closures that calls put somewhere
    captured:     Array!{u32}              // Regions that the captures of this closure show, as its parameters do
    resultShows:  Array!{u32}              // Regions that a store judged as a part of the result
    resultEscapes: Array!{ResultEscape}    // Local loans already reported on the way to a copy of the result
    holders:      Array!{u32}              // Regions of the closures that belong to the function
    captures:     u32 = NoValue            // Region of what this closure captured
    called:       HashTable!{u32, u32}     // By instruction: a closure that it calls
    circles:      Array!{MemoryCircle}
    callees:      Array!{u32}     // By instruction: function of the program that it calls, or `NoValue`
    loads:        Array!{u32}     // By value: the only instruction that writes it, when it reads the memory, or `NoValue`
    firstFinding: u64             // Findings of the other functions
    firstSilent:  u64             // The same in `silentFindings`
    drops:        Array!{MemoryDrop}
    shownTypes:   Array!{ShownType}         // For one call
    keptOnce:     MarkTable                 // What `kept` has
    steps:        Array!{ShownStep}
    stepped:      RegionGoals               // The objects read by their own type
    steppedParts: MarkTable                 // The others, by place, type, and what is looked for
    found:        Array!{GoalPart}          // By the last search
    goals:        MemoryGoals
    shownCall:    u32                       // Its number
    shownLists:   MarkTable     // By what a search asked: its place in `lists`
    lists:        Array!{ShownList}
    listed:       Array!{ShownPart}
    seen:         Array!{SeenRegion}     // What the searches of `lists` read without a type
    seenNow:      Array!{SeenRegion}     // The same, for the last one
    unlisted:     u64              // Types for which the search read more than types, so that its answer can change
    shared:       RegionVisits     // Outlines that another region took during the same search
    far:          MarkTable        // By type: region of the objects that no name leads to
    deep:         MarkTable        // By type: region of the objects of one value that are behind many addresses
    visits:       RegionVisits
    climbs:       RegionVisits
    behindSeen:   RegionVisits     // Regions behind the place under judgment
    startsSeen:   RegionVisits     // For [[isOneOf]]: the objects that a clause names
    holdersSeen:  RegionVisits     // The places that have their addresses
    partsSeen:    RegionVisits     // The regions that the search met
    followed:     RegionVisits     // By region, twice, with one more behind a view: those whose links the search followed
    keepsGlobal:  bool                  // What the clause names is a variable of the program
    isNarrow:     bool     // Only what a clause names is looked for, and not what it leads to
    isAtField:    bool     // The field that keeps shows the object that is named, and none that this one leads to
    climbGoal:    ClimbGoal
    nearest:      Array!{MemoryRoot}
    nearestSeen:  MarkTable
    climbLists:   MarkTable     // By what a search asked: the first of what it found in `climbKept`, and how many follow
    judgedClimbs: MarkTable     // The same for the events, by place
    climbKept:    Array!{MemoryRoot}
    isSettled:    bool                   // The regions no longer change
    named:        Array!{RegionLink}     // From an outline to the regions that a variable or a parameter names, `next` being the outline
    climbCount:   Array!{u32}            // By region: how many of its parts the search of where a place comes from has
    climbParts:   MarkTable              // These parts
    climbWhole:   RegionVisits     // The same, for those that are whole: by region, twice, with one more behind something
    waysSeen:     RegionVisits     // For [[bringsView]]: the regions met, twice, with one more behind something
    waysList:     Array!{u32}      // The same, in order
    current:      u32                    // Instruction that the first walk reads
    effect:       u32 = NoValue          // Region of the value whose end is read, as in [[Compiler.Semantic.MemoryEvent]]
    given:        Array!{u32}            // By value: function of the program that it is the address of, or `NoValue`
    uses:         Array!{StrictMark}     // What statements read without an instruction, in the order of the code
    openUses:     Array!{bool}           // Beside each one: it is before the trusted block that starts at its instruction
    useMarks:     Array!{u64}            // Beside each one: its place among the marks
    nextUse:      u64
    threads:      Array!{StrictMark}     // Addresses of the variables `tls`
    installs:     Array!{u32}            // Calls that install a context, in the order of the code
    installed:    Array!{u64}            // By instruction, when there is such a call: set of the contexts that can be current
    contextRegion: u32   = NoValue       // Context that the function was entered with, once it asked for its address

    // Used by the search of what an event ends.
    backStart:    Array!{u32}
    backLinks:    Array!{RegionLink}
    stamps:       Array!{u32}
    stamp:        u32
    queue:        Array!{u32}
    roots:        Array!{MemoryRoot}
    climbed:      Array!{MemoryRoot}
    outside:      Array!{u8}      // By region, as [[Compiler.Semantic.OnlyLocal]] and the next ones tell
    lentOut:      Array!{u32}     // Variables of the function that it writes where others can read
    madeOut:      Array!{MadeOut}     // By region, who can reach it by an object that the function made and stored elsewhere; empty without one
    storedLinks:  Array!{RegionLink}     // The ones that tell where the function stored such an object, `next` being the place
    sharing:      Array!{u32}     // Calls that can find such an object and write its address elsewhere
    leadingStart: Array!{u32}
    hasLeading:   bool            // It is the one of the function
    leading:      Array!{u32}
    rootsOf:      Array!{u64}      // By region, twice, with one more behind a view: the parameters that it leads to, as bits
    isQueued:     Array!{bool}     // The same: it waits in `queue`
    tied:         TiedGraphs       // Regions of the functions that can be judged again
    innerStores:  Array!{MemoryStore}      // What a call leaves in an object that a place shows, with the region of this one
    lostFrom:     Array!{u32}              // Beside each type: the region that has it
    lost:         Array!{TypeId}           // What the store being judged gives as bytes, as [[Compiler.Semantic.MemoryChecker.readLost]]
    toldStores:   MarkTable        // By instruction, place and parameter: a store of this instruction was refused for it
    farStores:    MarkTable        // By what a store gives and parameter: whether no clause can say it
    hasRoots:     bool             // `rootsOf` is read
    hasMade:      bool             // A call gave an object to the function
    storeGoal:    MemoryRoot       // Where the last store that was judged goes, or a variable of the function when it does not go out
    carriedTo:    MarkTable        // Objects that the function made, with the places that show them: these are judged
    carried:      Array!{CarriedView}     // The views that go with these objects
    walks:        Array!{CarriedWalk}     // The part of `carried` of each one
    carries:      Array!{u64}             // By region of an object that the function made, as `rootsOf`: what goes with it
    madeList:     Array!{u32}             // These objects
    hasCarried:   bool                    // `carries` is read
    levelOf:      Array!{u8}              // By region, during a walk: how far it is
    madeOf:       u32              // Objects that the function called now can have made, or `NoValue`
    namedCount:   u64              // The first places that a result shows, which the signature of the function called names
    isOnlyNumbers: bool     // The signature of the function called names numbers alone for its result, and its body was judged
    namedParts:   Array!{ShownPart}        // What the `result keeps` clauses of this function name
    madeTypes:    MarkTable                // By type: what the objects that a new one owns have in their turn
    madeCalls:    Array!{u32}              // Calls that made the objects that a result shows, in a function that says `result keeps`
    madeType:     TypeId                   // Type of the view that is followed, or `Invalid`
    showsNamed:   bool                     // The object that is judged can show what the clauses name
    shownCalls:   Array!{u32}              // Those whose object a view of another one shows
    madeValues:   Array!{u64}              // Values that were followed to find them
    movedObjects: Array!{MovedObjects}     // Lists that went elsewhere, when the function says `result keeps`
    writers:      Array!{u32}              // By value: the last instruction that writes it
    hasWriters:   bool                     // `writers` is read
    madeAt:       u32 = NoValue            // Store of the last result whose objects were all judged this way
    keptTypes:    Array!{TypeId}          // What the views of the place that keeps can show
    keptObjects:  Array!{ShownObject}     // The objects that they show

    // Used by one function at a time, for the time of a walk.
    slotOf:  Array!{u32}     // By value: the variable that it is the address of, or `NoValue`
    stayBlocks: Array!{u32}     // By variable: the block whose elements it holds for, see `readStay`
    stayTakes:  Array!{StayTake}
    sames:   Array!{u32}
    firstOf: Array!{u32}     // First variable of each scope, `nextOf` having the next ones
    nextOf:  Array!{u32}     // By region: where its next link goes
    ways:    WayTable
    cover:        WayCover
    written:      WayWritten

    partSteps:   Array!{MemoryRoot}     // Places above the content that ends
    partSeen:    RegionVisits           // Regions of these
    partAsked:   RegionVisits           // By region, four times: the parts already judged for this event
    reached:     Array!{u32}            // Regions that a search from a place found
    reachedSeen: RegionVisits           // These
    shownEnded:   Array!{u32}           // Regions of the last search that a view leads to, among what a call ends
    endedSeen:   RegionVisits           // Regions that the event under judgment ends
    outlineSeen: MarkTable              // By outline and part of a place: its regions were already looked at
    looseTypes:  MarkTable              // Types with a region that can be any part of something
    wordTargets: MarkTable              // By region and offset: an address at this offset shows it
    shownFirst:  MarkTable              // By type and offset: the first region that such an address shows
    joined:      Array!{u64}            // Two regions to make one
    outerCodes:  MarkTable              // Regions that others can reach and that have a closure of the function
    staying:     Array!{u32}            // Closures that such a region can have
    brought:     Array!{ClosureList}    // Closures that go to another place with the list that owns them
    hidden:      Array!{HiddenCode}     // Closures that go to a field without a mark
    unnamed:     u32                    // The closure among the parameters that no clause names, for the last of them

    flow:  MemoryFlow
    split: MemorySplit
}

impl MemoryChecker
{
    // Adds to `findings` the mistakes of a function.
    mtd check(function: *const StrictFunction, findings: *Array!{StrictFinding})
        where .code keeps function
        where .info keeps function
        where .marks keeps function
        where .effects keeps function
        where .program keeps function
        where .signatures keeps function
        where .types keeps function
        where ends .facts
        where ends findings
    {
        .program    = function.program
        .signatures = function.signatures
        .effects    = function.effects
        .info       = function.info
        .index      = function.index
        .findings   = findings
        .types.start(function.program, ref function.signatures.structs)
        .types.view(moduleOf(function.program, function.info.unit))
        .firstFinding = findings.count
        .firstSilent  = .silentFindings.count
        .judge(function)
        .judgeApart(function)
        .refuseLarge()
        .judgeRaws()
        .findings = null
    }

    private mtd judge(function: *const StrictFunction)
        where .code keeps function
        where .marks keeps function
    {
        // The variables are split in a copy, which these show next.
        .code  = function.code
        .marks = function.marks
        .graph.clear()
        .tolds.clear()
        .casts.clear()
        .wholes.clear()
        .toldAt.clear()
        .splitVariables()
        .start()
        .readParams()
        .readMarks()
        .copyMarks()
        .readContexts()
        .readAll()
        .keepStays()
        .runClosures()
        .readScopes()
        .readCases()
        .readOwnersEnd()
        .readShared()
        .nameOwnViews()
        .readModuleCalls()
        let known = .events.count
        .addLaterEnds()
        .finish()
        .judgeLaterEnds(known)
        .endHeld()
        if not .graph.isOver()
        {
            .findSelfStores()
            .judgeStores()
            .readShownByCalls()
            .judgeItems()
            .judgeEvents()
            .judgeArguments()
            .judgeCircles()
            .judgeCodes()
            .judgeCreations()
            .judgeUps()
            .judgeDrops()
            .judgePrototype()
            .followViews()
        }
    }

    // Refuses the operations that nothing proves. Trusted code keeps them.
    private mtd judgeRaws()
    {
        let program = unwrap .program
        for ref mark in .marks!.raws
        {
            var finding = StrictFinding{unit: mark.unit, start: mark.start, length: mark.length, id: .StrictErrUntrustedOperation}
            if mark.kind == .Counted
            {
                let name = program.simpleName(program.functions[mark.value].symbol)
                finding.args[0] = {"value", Format.toString("Memory.%", name)}
            }
            else if mark.kind == .Danger
            {
                let info = ref program.functions[mark.value]
                finding.args[0] = {"sym", String.from(program.simpleName(info.symbol))}
                finding.args[1] = {"reason", String.from(program.names.get(program.rareOf(ref info.attributes).danger))}
            }
            else
            {
                finding.args[0] = {"what", String.from(textOfRaw(mark.kind))}
            }

            .findings!.add(#move finding)
        }
    }

    // Refuses a function that needs more work than its size allows, and tells nothing else of it.
    private mtd refuseLarge()
    {
        if not .graph.isOver()
        {
            return
        }

        let info    = unwrap .info
        let program = unwrap .program
        let place   = program.placeOf(info.unit, info.node)
        let name    = info.symbol != 0 ? program.simpleName(info.symbol) : "this function"
        var finding = StrictFinding{unit: info.unit, start: place.start, length: place.length, id: .StrictErrFunctionTooLarge}
        finding.args[0] = {"sym", String.from(name)}
        .findings!.resize(.firstFinding)
        .silentFindings.resize(.firstSilent)
        .findings.add(#move finding)
    }

    // Adds to the signature of a function without clause what its body does.
    mtd tell(signature: *StrictSignature)
        where ends signature.found
        where signature.found keeps me
    {
        if signature.isInferred
        {
            signature.found   = .facts
            signature.isFound = not .graph.isOver()
            signature.leaves  = .leaves
            signature.blockViews = .blockViews
            signature.runsModule = .hasSilentEnd or not .moduleCalls.isEmpty()
        }
    }

    private mtd start()
    {
        let code  = unwrap .code
        let count = code.values.count
        .graph.limit = MinSteps + code.code.count * StepsPerInstruction
        .globals.clear()
        .globalList.clear()
        .loose.clear()
        .givenItems.clear()
        .newObjects.clear()
        .many.clear()
        .far.clear()
        .hasMade = false
        .shownLists.clear()
        .lists.clear()
        .listed.clear()
        .seen.clear()
        .events.clear()
        .stores.clear()
        .movedObjects.clear()
        .innerStores.clear()
        .items.clear()
        .gives.clear()
        .moved.clear()
        .movedPlain.clear()
        .stales.clear()
        .staleAts.clear()
        .indexed.clear()
        .moveAts.clear()
        .facts.clear()
        .ownViews.clear()
        .leaves = 0
        .blockViews = 0
        .uses.clear()
        .openUses.clear()
        .useMarks.clear()
        .threads.clear()
        .installs.clear()
        .contextRegion = NoValue
        .kept.clear()
        .hidden.clear()
        .brought.clear()
        .codeSearch.start()
        .returnOnly.clear()
        .keptOnce.clear()
        .captured.clear()
        .captures = NoValue
        .called.clear()
        .circles.clear()
        .drops.clear()
        reset(ref .given, count, NoValue)
        reset(ref .loads, count, NoValue)
        reset(ref .callees, code.code.count, NoValue)
        for ref inst, i in code.code where inst.op == .Call or inst.op == .CallHost
        {
            .callees[i] = .signatures!.calledBy(inst)
        }

        .nextUse   = 0
        .isSettled = false
        .ended.clear()
        .allowed.clear()
        .allowedPlace.clear()
        .classes.clear()
        .paramPlace.clear()
        .result = NoValue
        .error  = NoValue
        reset(ref .regionOf, count, NoValue)
        reset(ref .changedAt, count, 0_u32)
        .hasChoices = false
        .current    = 0
        reset(ref .shiftOf, count, 0_u64)
        reset(ref .baseOf, count, NoValue)
        reset(ref .pairOf, count, NoValue)
        reset(ref .writes, count, 0_u32)
        .hasWriters = false
        reset(ref .constants, count, AnyOffset)
        reset(ref .indexFrom, count, AnyOffset)
        reset(ref .scales, count, 1_u64)
        reset(ref .typeOf, count, Native.Invalid)
        reset(ref .nameOf, count, 0_u32)
        reset(ref .slotRegion, code.slots.count, NoValue)
        reset(ref .slotName, code.slots.count, 0_u32)
        reset(ref .stayBlocks, code.slots.count, NoValue)
        .stayTakes.clear()
        reset(ref .isEnd, code.code.count + 1, false)
        reset(ref .isTrusted, code.code.count + 1, false)
        for at in .marks!.ends
        {
            .isEnd[at] = true
        }

        for i in count
        {
            .baseOf[i] = cast(u32, i)
        }

        for ref inst in code.code where inst.dst != NoValue and inst.op != .Branch
        {
            .writes[inst.dst] += 1
        }

        for ref inst in code.code where inst.op == .Const and .writes[inst.dst] == 1
        {
            .constants[inst.dst] = inst.imm
        }

        for mark, i in .marks.strict where mark.kind == .Use
        {
            .uses.add(mark)
            .uses.backPtr().first = .valueAt(mark.first, mark.last)
            .openUses.add(false)
            .useMarks.add(i)
        }

        for mark in .marks.strict where mark.kind == .Thread
        {
            .threads.add(mark)
        }

        for mark in .marks.strict where mark.kind == .Trusted
        {
            for i in mark.first until mark.last
            {
                .isTrusted[i] = true
            }

            // A statement without an instruction, just before the block, reads at the first instruction of the block: it is not trusted.
            for ref use, i in .uses where use.last == mark.first and .useMarks[i] < mark.what
            {
                .openUses[i] = true
            }
        }
    }

    // Gives a region to each parameter, and reads the clauses of the function.
    private mtd readParams()
    {
        let program = unwrap .program
        let info    = unwrap .info
        let types   = ref program.types
        var at      = 0_u32
        if returnsInMemory(program, info.returnType)
        {
            .result = .graph.add(.Result, 0, info.returnType)
            .bind(0, .result, 0)
            at = 1
        }

        for i in info.paramCount
        {
            let param  = ref program.params[info.firstParam + i]
            let type   = types.plainOf(param.type)
            let kind   = types.storageKind(type)
            let isHeld = TypeTable.isAggregate(kind)
            let target = isHeld ? type : .types.targetOf(type)
            var place  = MemoryPlace{type: target, base: at, isHeld: isHeld, flags: .Param, root: i}
            if isHeld or kind != .Function and (TypeTable.isAddress(kind) or TypeTable.isPair(kind))
            {
                let isLasting = staysAlways(types, type, .signatures!.structs.allocator)
                place.region = .graph.add(isLasting ? .Fixed : isHeld ? .Param | .Given : .Param, i, target)
                .bind(at, place.region, 0)
            }

            .paramPlace.add(place)
            .nameOf[at] = param.name
            if TypeTable.isPair(kind)
            {
                .pairOf[at + 1] = at
            }

            at += TypeTable.isPair(kind) ? 2_u32 : 1
        }

        let marks = unwrap .marks
        if marks.errorValue != NoValue
        {
            .error = .graph.add(.Result, 1, .signatures!.structs.error)
            .bind(marks.errorValue, .error, 0)
            at = Math.max(at, marks.errorValue + 1)
        }

        if info.isClosure and at < .code!.paramCount
        {
            // What the closure captured.
            let place = MemoryPlace{region: .graph.add(.Param, info.paramCount, Native.Invalid), base: at}
            .graph.regions[place.region].isShowing = true
            .bind(at, place.region, 0)
            .paramPlace.add(place)
            .captures = place.region
            .readCaptures(place.region)
        }

        .readApart()
        let signature = .signatures!.of(.index)
        for ref clause in signature.clauses where clause.kind == .Ends
        {
            for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let place = placeOfEnd(program, info, written)
                if place.root == .Class
                {
                    .classes.add(place)
                }
                else
                {
                    let found = .resolve(ref place, .paramPlace.toSlice())
                    if found.region != NoValue
                    {
                        .allowed.add(found)
                        .allowedPlace.add(place)
                    }
                }
            }
        }
    }

    // Finds the part of the regions that a place of a signature names, once its parameters are `params`.
    mtd resolve(place: *const StrictPlace, params: [..] const MemoryPlace)->MemoryPlace
    {
        var result: MemoryPlace
        switch place.root
        {
        case .Param:
            if place.index >= params.count
            {
                return {}
            }

            result = params[place.index]

        case .Global:
            result = {region: .globalRegion(place.index), type: .program!.symbols[place.index].type, flags: .Global, root: place.index}

        default:
            return {}
        }

        result.bytes = place.bytes
        if result.region == NoValue or place.count == 0
        {
            return result
        }

        result.isHeld = false
        if result.indexedSize != 0
        {
            let first = place.steps[0].first
            if place.count != 1 or first > result.size or place.steps[0].size > result.size - first
            {
                result.indexedSize = 0
            }
        }

        for k in place.count
        {
            let step = ref place.steps[k]
            if k != 0
            {
                let word = .graph.wordAt(result.region, result.first, ref .types)
                .goBehind(ref result, word)
            }

            result.first = shifted(result.first, step.first)
            result.size  = step.size
        }

        result.type = place.type
        return result
    }

    // Moves a place to what one of its words shows.
    private mtd const goBehind(place: *MemoryPlace, word: u32)
    {
        place.base   = NoValue
        place.holder = place.region
        place.from   = .graph.words[word].offset
        place.region = .graph.words[word].target
        place.first  = .graph.words[word].shift
    }

    mtd globalRegion(symbol: SymbolId)->u32
        where ends .graph.regions
    {
        let known = .globals.find(symbol)
        if known != Swag.U64.Max
        {
            return cast(u32, known)
        }

        let region = .graph.add(.Global, symbol, .program!.types.plainOf(.program.symbols[symbol].type))
        .globals.set(symbol, region)
        .globalList.add({symbol, region})
        return region
    }

    // Reads the types and the names of the variables.
    private mtd readMarks()
    {
        let code   = unwrap .code
        let types  = ref .program!.types
        let slotOf = ref .slotOf
        reset(slotOf, code.values.count, NoValue)

        // Each arm of a choice takes again the address of the variable that has the result.
        let sames = ref .sames
        reset(sames, code.values.count, 0_u32)
        for ref inst in code.code where inst.op == .SlotAddress and inst.imm == 0 and inst.dst != NoValue
        {
            if sames[inst.dst] == 0
            {
                slotOf[inst.dst] = inst.a
            }

            sames[inst.dst] += slotOf[inst.dst] == inst.a ? 1_u32 : 0
        }

        for i in code.values.count where sames[i] != .writes[i]
        {
            slotOf[i] = NoValue
        }

        for ref inst in code.code where inst.op == .Copy and inst.dst != NoValue and .writes[inst.dst] == 1 and not .isTurn(inst.dst)
        {
            slotOf[inst.dst] = slotOf[inst.a]
        }

        for i in code.slots.count
        {
            .slotRegion[i] = .graph.add(.Local, cast(u32, i), Native.Invalid)
        }

        for mark in .marks!.strict where mark.kind == .Place and mark.what != 0
        {
            let slot = slotOf[mark.first]
            let type = types.plainOf(mark.what)
            if slot != NoValue
            {
                .hintSlot(slot, type)
            }
            else if not TypeTable.isAggregate(types.storageKind(type)) and mark.first >= code.paramCount
            {
                .typeOf[mark.first] = type
                if TypeTable.isPair(types.storageKind(type))
                {
                    .pairOf[mark.first + 1] = mark.first
                }
            }
        }

        for ref mark in .marks.places where mark.name != 0
        {
            .nameOf[mark.value] = mark.name
            if slotOf[mark.value] != NoValue
            {
                .slotName[slotOf[mark.value]] = mark.name
            }
        }

        // What a call writes or reads in a variable tells its type too.
        for ref inst in code.code where inst.op == .Call or inst.op == .CallHost
        {
            let callee = .signatures!.calledBy(inst)
            if callee == NoValue
            {
                continue
            }

            let info = ref .program.functions[callee]
            let args = rangeOf(ref code.arguments, inst.b, inst.imm)
            var at   = 0_u32
            if returnsInMemory(.program, info.returnType) and args.count != 0
            {
                if slotOf[args[0]] != NoValue
                {
                    .hintSlot(slotOf[args[0]], types.plainOf(info.returnType))
                }

                at = 1
            }

            for i in info.paramCount
            {
                let type = types.plainOf(.program.params[info.firstParam + i].type)
                let kind = types.storageKind(type)
                let goal = TypeTable.isAggregate(kind) ? type : kind == .Pointer ? .types.targetOf(type) : 0_u32
                if at < args.count and goal != Native.Invalid and slotOf[args[at]] != NoValue
                {
                    .hintSlot(slotOf[args[at]], goal)
                }
                else if at < args.count and kind == .Variadic and slotOf[args[at]] != NoValue
                {
                    // The arguments that follow each other are in a variable of the call.
                    .graph.hint(.slotRegion[slotOf[args[at]]], .types.targetOf(type))
                }

                at += TypeTable.isPair(kind) ? 2_u32 : 1
            }
        }
    }

    private mtd hintSlot(slot: u32, type: TypeId)
    {
        if type == Native.U8 or type != Native.Invalid and .program!.types.sizeOf(type) == .code!.slots[slot].size
        {
            .graph.hint(.slotRegion[slot], type)
        }
    }

    // Reads the types of what a closure captured. It shows everything, except what moved in it.
    private mtd readCaptures(region: u32)
    {
        let program = unwrap .program
        let info    = unwrap .info
        var words: Array!{AddressWord}
        for i in info.firstCapture until info.firstCapture + info.captureCount
        {
            let capture = ref program.closureCaptures[i]
            if capture.isAddress
            {
                let word = .graph.addWord(region, capture.offset, {offset: capture.offset, size: 8, target: capture.type, use: .View})
                .captured.add(.graph.words[word].target)
                continue
            }

            words.clear()
            .listWords(capture.type, capture.offset, ref words)
            for ref word in words where word.use != .None
            {
                var fact = deref word
                fact.use = capture.isOwned ? word.use : AddressUse.View
                let index = .graph.addWord(region, word.offset, fact)
                if .program.types.plainOf(word.type) == .program.types.plainOf(capture.type)
                {
                    .captured.add(.graph.words[index].target)
                }
            }
        }
    }

    // Tells what a value leads to, beside what is known already.
    mtd bind(value: IrValue, region: u32, shift: u64)
        where ends .graph
        where ends .returnOnly
    {
        if region == NoValue
        {
            return
        }

        let place = .types.sharedPlace(.graph.regions[.graph.find(region)].type, shift).first
        if .regionOf[value] == NoValue
        {
            .regionOf[value]  = region
            .shiftOf[value]   = place
            .changedAt[value] = .current
            return
        }

        if not .chooses(value, region, shift)
        {
            .graph.unite(.regionOf[value], region)
        }

        if .shiftOf[value] != place and .shiftOf[value] != AnyOffset
        {
            .shiftOf[value]   = AnyOffset
            .changedAt[value] = .current
        }
    }

    // Gives a value that shows one of two places a region of its own, inside both. It keeps both places apart when the value can only
    // be returned, or when there are no addresses that the value could read or write in each place.
    private mtd chooses(value: IrValue, region: u32, shift: u64)->bool
        where ends .graph
        where ends .returnOnly
    {
        let known  = .graph.find(.regionOf[value])
        let next   = .graph.find(region)
        let first  = ref .graph.regions[known]
        let second = ref .graph.regions[next]
        if known == next
        {
            return true
        }

        let isPlace = first.type != Native.Invalid and
                      first.type == second.type and
                      not first.isEmpty and
                      not second.isEmpty and
                      not .graph.isFixed(known) and
                      not .graph.isFixed(next)
        if not isPlace or not .types.isWordless(first.type) and
                          not (shift == 0 and .shiftOf[value] == 0 and first.type == .types.targetOf(.info!.returnType) and .isOnlyReturned(value))
        {
            return false
        }

        if .isChoice(known) and .hasChoice(known, next)
        {
            return true
        }

        .changedAt[value] = .current
        if .isChoice(next) and .hasChoice(next, known)
        {
            .regionOf[value] = next
            return true
        }

        // Two choices are one: none is inside another one that is inside it.
        if .isChoice(known) and .isChoice(next)
        {
            return false
        }

        var choice = known
        if not .isChoice(known)
        {
            choice = .graph.add(.Zero, 0, first.type)
            .graph.regions[choice].isChoice = true
            .hasChoices = true
            .graph.regions[choice].isEmpty = true
            .addChoice(choice, known)
            .regionOf[value] = choice
        }

        .addChoice(choice, next)
        return true
    }

    // Tells whether returning a value is the only way the function reads it.
    private mtd isOnlyReturned(value: IrValue)->bool
        where ends .returnOnly
    {
        if .returnOnly.isEmpty()
        {
            let code = unwrap .code
            reset(ref .returnOnly, code.values.count, false)
            for ref inst in code.code where inst.op == .Return and inst.type == .I64 and inst.a != NoValue
            {
                .returnOnly[inst.a] = true
            }

            for ref inst in code.code where inst.op != .Return
            {
                let traits = traitsOf(inst)
                if traits & .ReadsA
                {
                    .returnOnly[inst.a] = false
                }

                if traits & .ReadsB
                {
                    .returnOnly[inst.b] = false
                }

                if traits & .ReadsDst
                {
                    .returnOnly[inst.dst] = false
                }

                if traits & .ReadsImm
                {
                    .returnOnly[inst.imm] = false
                }
            }

            for arg in code.arguments where arg != NoValue
            {
                .returnOnly[arg] = false
            }
        }

        return .returnOnly[value]
    }

    private mtd const isChoice(region: u32)->bool => .graph.regions[region].isChoice and .graph.regions[region].flags == .Zero

    // Makes one region again of a choice and of the places that it can be, when something ends or moves there: it is then each one of them.
    private mtd settleChoices()
    {
        if not .hasChoices
        {
            return
        }

        for i in .events.count
        {
            let event = .events[i]
            for region in [event.place.region, event.effect, event.object, event.wayRegion, event.closure] where region != NoValue
            {
                .settleChoice(region)
            }
        }

        for i in .moved.count
        {
            .settleChoice(.moved[i].region)
        }
    }

    private mtd settleChoice(region: u32)
        where ends .graph
    {
        var goals: Array!{u32}
        while .graph.regions[.graph.find(region)].isChoice
        {
            let start = .graph.find(region)
            let item  = ref .graph.regions[start]
            item.isChoice = false
            goals.clear()
            var at = item.firstLink
            while at != NoValue
            {
                let link = ref .graph.links[at]
                if link.kind == .Inside and link.from == StoredPart
                {
                    goals.add(link.region)
                }

                at = link.next
            }

            for goal in goals
            {
                .graph.unite(start, goal)
            }
        }
    }

    // Returns whether a choice has a region among those that it can be.
    private mtd const hasChoice(choice, region: u32)->bool
    {
        var at = .graph.regions[choice].firstLink
        while at != NoValue
        {
            let link = ref .graph.links[at]
            at = link.next
            if link.kind == .Inside and .graph.find(link.region) == region
            {
                return true
            }
        }

        return false
    }

    private mtd addChoice(choice, region: u32)
        where ends .graph
    {
        .graph.putInside(choice, {kind: .Inside, region: region, first: 0, size: WholeSize, from: StoredPart})
        .graph.regions[choice].isLoose = true
    }

    // ------------------------------------------------------------------------------------------------
    // Reports

    // Adds a mistake at an instruction.
    mtd report(id: DiagnosticId, at: u32, args: StrictArgument...)
    {
        .reportAt(id, .positionAt(at), args)
    }

    // Returns the source that a position is in, or `NoValue`. It is nearly always the one of the function.
    private mtd const unitAt(position: u32)->u32
    {
        let units = ref .program!.units
        if .info != null and isIn(ref units[.info.unit], position)
        {
            return .info.unit
        }

        for ref unit, i in units where isIn(unit, position)
        {
            return cast(u32, i)
        }

        return NoValue
    }

    mtd reportAt(id: DiagnosticId, position: u32, args: StrictArgument...)
    {
        let program = unwrap .program
        let i       = .unitAt(position)
        if i == NoValue
        {
            return
        }

        // The tokens follow each other.
        let unit  = ref program.units[i]
        let items = ref unit.syntax.tokens.items
        let start = position - unit.base
        var low   = 0_u64
        var high  = items.count
        while low < high
        {
            let middle = (low + high) / 2
            if items[middle].start < start
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        var finding = StrictFinding{unit: i, start: start, length: low < items.count and items[low].start == start ? items[low].shortLength : 1, id: id}
        for k in Math.min(args.count, 3)
        {
            finding.args[k] = args[k]
        }

        finding.owner = .index
        .findings!.add(#move finding)
    }

    // Returns the place of an instruction in the source of the function: a macro can be in another one.
    mtd positionAt(at: u32)->u32
    {
        let program  = unwrap .program
        let unit     = ref program.units[.info!.unit]
        let code     = ref .code!.code
        let position = at < code.count ? code[at].position : 0_u32
        if position != 0 and position >= unit.base and position - unit.base < unit.source.count()
        {
            return position
        }

        var best  = 0_u32
        var width = Swag.U32.Max
        for ref mark in .marks!.strict where mark.kind == .Scope and
                                             mark.position != 0 and
                                             mark.position >= unit.base and
                                             mark.position - unit.base < unit.source.count()
        {
            if mark.first <= at and at <= mark.last and mark.last - mark.first < width
            {
                best  = mark.position
                width = mark.last - mark.first
            }
        }

        return best
    }
}

// Returns whether a position of the program is in a source that the errors can name.
private func isIn(unit: *const SourceUnit, position: u32)->bool
{
    return not unit.isOwn and position >= unit.base and position - unit.base < unit.source.count()
}

// Returns what the message says of an operation that nothing proves.
private func textOfRaw(kind: RawKind)->string
{
    switch kind
    {
    case .Index:   return "the element of a block without a bound"
    case .Number:  return "an address made from a number"
    case .Type:    return "an address that another type is read through"
    case .Const:   return "the write that '#unconst' opens"
    case .Slice:   return "the count of this view"
    case .Foreign: return "what a foreign function does"
    case .Memory:  return "what these bytes are, or how many,"
    case .Counted: return "how many bytes there are"
    case .Allocator: return "how long this allocator keeps what it gives"
    case .Union:   return "that this field of the union was written last"
    case .Code:    return "that a function of this type is at the address"
    case .Address: return "what is at this address, and how long,"
    case .Object:  return "that each of these objects starts or ends its life once"
    case .Danger:  return "what this function asks of its callers"
    case .Bare:    return "what this function does with an address without a type"
    case .Forged:  return "that this number is a value of its enum"
    case .Overwrite: return "that no task uses the lock or the atomic that this writes over"
    case .CopyLock:  return "that no task holds the lock that this copies"
    }
}
