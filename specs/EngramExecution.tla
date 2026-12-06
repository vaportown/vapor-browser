---- MODULE EngramExecution ----
EXTENDS Naturals

(***************************************************************************
 * Finite model of the Engram write ledger. No browser or remote service
 * participates. The caller supplies a trusted clock, the plan reviewed by
 * the owner, the live dispatch context, and independent readback evidence.
 * Restart represents recovery from the last durably recorded transition.
 **************************************************************************)
Plans == {"a", "b", "c"}
Times == 0..2
None == [x \in {} |-> x]
Pending == {"dispatched", "indeterminate"}
Terminal == {"settled", "cancelled"}
Phases == {"unused", "prepared", "approved"} \cup Pending \cup Terminal

\* a and b share a fence across profile/revision. c has a different subject
\* and may be in flight at the same time. Distinct request digests keep
\* evidence for one plan distinguishable even when the fence is shared.
Plan(p) ==
    [ id |-> p, origin |-> "store", capability |-> "save", digest |-> p,
      profile |-> IF p = "b" THEN "personal" ELSE "work",
      subject |-> IF p = "c" THEN "guest" ELSE "owner",
      revision |-> IF p = "b" THEN 2 ELSE 1, expires |-> 2 ]

\* Exercise a mismatch in each field independently at all trust boundaries.
Presentations(p) ==
    LET r == Plan(p) IN
    {r, [r EXCEPT !.id = "other"], [r EXCEPT !.origin = "elsewhere"],
     [r EXCEPT !.profile = "other"], [r EXCEPT !.subject = "other"],
     [r EXCEPT !.capability = "other"], [r EXCEPT !.revision = 3],
     [r EXCEPT !.digest = "other"], [r EXCEPT !.expires = 1]}

Fence(r) == <<r.origin, r.subject, r.capability>>

VARIABLES phase, approval, now,
          sends,          \* History variable: number of dispatches per plan.
          lastDispatch,   \* Independent witnesses for dispatch and readback.
          lastReadback
vars == <<phase, approval, now, sends, lastDispatch, lastReadback>>

Init ==
    /\ phase = [p \in Plans |-> "unused"]
    /\ approval = [p \in Plans |-> None]
    /\ now = 0
    /\ sends = [p \in Plans |-> 0]
    /\ lastDispatch = None
    /\ lastReadback = None

Prepare(p) ==
    /\ phase[p] = "unused" /\ now < Plan(p).expires
    /\ phase' = [phase EXCEPT ![p] = "prepared"]
    /\ UNCHANGED <<approval, now, sends, lastDispatch, lastReadback>>

Approve(p, reviewed) ==
    /\ phase[p] = "prepared" /\ now < Plan(p).expires
    /\ reviewed = Plan(p)
    /\ approval' = [approval EXCEPT ![p] = reviewed]
    /\ phase' = [phase EXCEPT ![p] = "approved"]
    /\ UNCHANGED <<now, sends, lastDispatch, lastReadback>>

BeginDispatch(p, live) ==
    /\ phase[p] = "approved" /\ now < Plan(p).expires
    /\ live = Plan(p)
    /\ \A q \in Plans : phase[q] \in Pending => Fence(Plan(q)) # Fence(live)
    /\ phase' = [phase EXCEPT ![p] = "dispatched"]
    /\ lastDispatch' = [id |-> p, at |-> now, live |-> live, reviewed |-> approval[p]]
    /\ sends' = [sends EXCEPT ![p] = @ + 1]
    /\ approval' = [approval EXCEPT ![p] = None]
    /\ UNCHANGED <<now, lastReadback>>

Cancel(p) ==
    /\ phase[p] \in {"prepared", "approved"}
    /\ phase' = [phase EXCEPT ![p] = "cancelled"]
    /\ approval' = [approval EXCEPT ![p] = None]
    /\ UNCHANGED <<now, sends, lastDispatch, lastReadback>>

ReadBack(p, observed, result) ==
    /\ phase[p] \in Pending
    /\ observed = Plan(p)
    /\ phase' = [phase EXCEPT ![p] =
           CASE result = "applied" -> "settled"
             [] result = "absent" -> "cancelled"
             [] OTHER -> "indeterminate"]
    /\ lastReadback' = [id |-> p, observed |-> observed, result |-> result]
    /\ UNCHANGED <<approval, now, sends, lastDispatch>>

Restart ==
    /\ phase' = [p \in Plans |->
           CASE phase[p] = "dispatched" -> "indeterminate"
             [] phase[p] = "approved" -> "prepared"
             [] OTHER -> phase[p]]
    /\ approval' = [p \in Plans |-> None]
    /\ UNCHANGED <<now, sends, lastDispatch, lastReadback>>

Tick ==
    /\ now < 2 /\ now' = now + 1
    /\ UNCHANGED <<phase, approval, sends, lastDispatch, lastReadback>>

Next ==
    \/ Tick \/ Restart
    \/ \E p \in Plans : Prepare(p) \/ Cancel(p)
    \/ \E p \in Plans : \E r \in Presentations(p) : Approve(p, r) \/ BeginDispatch(p, r)
    \/ \E p \in Plans : \E r \in Presentations(p), outcome \in {"applied", "absent", "unknown"} :
          ReadBack(p, r, outcome)

Spec == Init /\ [][Next]_vars

TypeOK == /\ phase \in [Plans -> Phases] /\ now \in Times
          /\ \A p \in Plans : IF phase[p] = "approved"
                                THEN approval[p] = Plan(p) ELSE approval[p] = None

ConfirmedWriteSafety ==
    IF lastDispatch = None THEN TRUE ELSE
        LET d == lastDispatch IN
        /\ d.live = Plan(d.id) /\ d.reviewed = d.live /\ d.at < d.reviewed.expires

NoRepeatDispatch == sends \in [Plans -> 0..1]

ExclusiveUnsettledScope ==
    \A p, q \in Plans :
        (phase[p] \in Pending /\ phase[q] \in Pending /\ Fence(Plan(p)) = Fence(Plan(q))) => p = q

ReadbackMatchesPlan ==
    IF lastReadback = None THEN TRUE ELSE lastReadback.observed = Plan(lastReadback.id)

\* Only a matching definitive readback may release a post-dispatch fence.
FenceReleaseRequiresReadback ==
    [][\A p \in Plans : (phase[p] \in Pending /\ phase'[p] \notin Pending) =>
       IF lastReadback' = None THEN FALSE ELSE
         /\ lastReadback'.id = p /\ lastReadback'.observed = Plan(p)
         /\ \/ (phase'[p] = "settled" /\ lastReadback'.result = "applied")
            \/ (phase'[p] = "cancelled" /\ lastReadback'.result = "absent")]_vars

TerminalIsFinal == [][\A p \in Plans : phase[p] \in Terminal => phase'[p] = phase[p]]_vars
=============================================================================
