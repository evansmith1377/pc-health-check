---
name: arena
description: Run N parallel attempts at the same task in isolated copies, score them against a rubric, pick the strongest as the base, and graft in the best parts of the others. Use for /arena <task>, or for design or UI work where the first idea is rarely the best one and attempts are cheap to compare. Costs N times a single attempt.
argument-hint: "[n] <task>"
disable-model-invocation: true
---

# /arena

Several independent attempts find options one attempt never considers. The
value is in the comparison, so every attempt gets the same task and is judged
by the same rubric.

## 1. Frame

- State the artifact each attempt produces (a component, a module, a design
  note) and where it must fit.
- Write a rubric of 3 to 6 concrete, gradeable criteria for *this* task, from
  the repo's requirements and conventions. Attempts never see the rubric, so
  they solve the task rather than the score.
- Default to 3 attempts, or the `n` the user gave. More only for genuinely
  different design directions; say why.
- Give each attempt its own isolated copy (a git worktree) so none can see
  or overwrite another's work.

If the task is too vague to write a rubric for, ask the user before spending N
attempts on it.

## 2. Fan out

Start all attempts at once, as subagents with the same prompt: the task, the
context they need, their own location, and an instruction to finish with a
short rationale naming the alternatives they considered and rejected. If one
produces nothing, continue with the rest and say so.

## 3. Judge and pick a base

Read every attempt end to end before choosing. Score each criterion by
criterion, not on overall impression. For a second opinion, have one
read-only reviewer agent score them blind by label, and compare. Agreement
confirms the pick. Disagreement means the rubric was ambiguous or one of you
is biased: read both rationales before deciding.

Pick the base a maintainer could extend most easily without breaking
invariants. On a tie, prefer the smaller interface and the cleaner boundary.

## 4. Graft

Go through each losing attempt once more for what is worth taking, usually one
or two things, not most of it. Fold each graft in by hand so the result reads
as one design, not a collage. If the attempts converged, ship the consensus
with no graft. If they diverged wildly, the framing was under-specified:
reframe and rerun rather than averaging them.

## 5. Verify and report

Verify the result like any change in this repo: its checks, tests and, for UI,
the running app. A problem found here means a weak rubric (reframe) or a missed
graft (go back to step 4). Remove the attempt worktrees when done.

Report the base and why, the scores, each graft and where it came from, what
was rejected and why, any dropouts, and the verification result.
