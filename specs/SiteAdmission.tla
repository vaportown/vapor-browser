---- MODULE SiteAdmission ----
EXTENDS Naturals

(***************************************************************************
 * A and B use the same site family in one profile. C uses another profile.
 * Both profiles learn the same viewer during a probe. Once learned, the
 * viewer must be reserved before even opening the next tab. This model
 * abstracts deadlines to remaining ticks: one for spacing, two for a stop.
 * The SQLite transaction and OS lock acquisition form one admission step.
 * Losing a process closes its descriptors but leaves every committed wait.
 **************************************************************************)
Calls == {"A", "B", "C"}
Profile(c) == IF c = "C" THEN "second" ELSE "first"
Profiles == {"first", "second"}
Keys == Profiles \cup {"viewer"}
Phases == {"idle", "probing", "active", "stopped"}

VARIABLES phase, held, known, delay,
          floor,      \* Independent witness of a provider's requested wait.
          early       \* Did a new reservation begin during a mandatory wait?
vars == <<phase, held, known, delay, floor, early>>

Init ==
    /\ phase = [c \in Calls |-> "idle"]
    /\ held = [c \in Calls |-> {}]
    /\ known = {}
    /\ delay = [k \in Keys |-> 0]
    /\ floor = [k \in Keys |-> 0]
    /\ early = FALSE

Free(keys) ==
    /\ \A c \in Calls : keys \cap held[c] = {}
    /\ \A k \in keys : delay[k] = 0

Reserve(c, keys) ==
    /\ Free(keys)
    /\ held' = [held EXCEPT ![c] = @ \cup keys]
    /\ delay' = [k \in Keys |-> IF k \in keys THEN 1 ELSE delay[k]]
    /\ early' = (early \/ (\E k \in keys : delay[k] > 0))
    /\ UNCHANGED floor

Begin(c) ==
    LET keys == {Profile(c)} \cup (IF Profile(c) \in known THEN {"viewer"} ELSE {})
    IN  /\ phase[c] = "idle"
        /\ Reserve(c, keys)
        /\ phase' = [phase EXCEPT ![c] = "probing"]
        /\ UNCHANGED known

Bind(c) ==
    LET missing == {"viewer"} \ held[c]
    IN  /\ phase[c] = "probing"
        /\ known' = known \cup {Profile(c)}
        /\ IF Free(missing)
           THEN /\ Reserve(c, missing)
                /\ phase' = [phase EXCEPT ![c] = "active"]
           ELSE /\ phase' = [phase EXCEPT ![c] = "idle"]
                /\ held' = [held EXCEPT ![c] = {}]
                /\ UNCHANGED <<delay, floor, early>>

Stop(c) ==
    /\ phase[c] \in {"probing", "active"}
    /\ phase' = [phase EXCEPT ![c] = "stopped"]
    /\ delay' = [k \in Keys |-> IF k \in held[c] THEN 2 ELSE delay[k]]
    /\ floor' = [k \in Keys |-> IF k \in held[c] THEN 2 ELSE floor[k]]
    /\ UNCHANGED <<held, known, early>>

Release(c, crash) ==
    /\ phase[c] # "idle"
    /\ phase' = [phase EXCEPT ![c] = "idle"]
    /\ held' = [held EXCEPT ![c] = {}]
    /\ delay' = [k \in Keys |->
          IF ~crash /\ k \in held[c] /\ delay[k] = 0 THEN 1 ELSE delay[k]]
    /\ UNCHANGED <<known, floor, early>>

Tick ==
    /\ delay' = [k \in Keys |-> IF delay[k] = 0 THEN 0 ELSE delay[k] - 1]
    /\ floor' = [k \in Keys |-> IF floor[k] = 0 THEN 0 ELSE floor[k] - 1]
    /\ UNCHANGED <<phase, held, known, early>>

Next == Tick \/ \E c \in Calls :
    Begin(c) \/ Bind(c) \/ Stop(c) \/ Release(c, FALSE) \/ Release(c, TRUE)

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in [Calls -> Phases] /\ held \in [Calls -> SUBSET Keys]
    /\ known \subseteq Profiles
    /\ delay \in [Keys -> 0..2] /\ floor \in [Keys -> 0..2]
    /\ early \in BOOLEAN

Exclusive ==
    \A a, b \in Calls : a # b => held[a] \cap held[b] = {}

ViewerProtected ==
    \A c \in Calls :
        /\ phase[c] # "idle" => Profile(c) \in held[c]
        /\ phase[c] = "active" => "viewer" \in held[c]
        /\ phase[c] = "probing" /\ Profile(c) \in known => "viewer" \in held[c]

WaitSurvivesRelease == \A k \in Keys : delay[k] >= floor[k]
NoEarlyReservation == ~early
====
