# Copyright (c) 2026, James W. Swent
#
# Distributed under the terms of the GPL license version 3.
#
# The full license is in the file LICENSE, distributed with this software.

"""
runner.jl - Julia wrappers for libsemigroups Runner base class

This file provides low-level Julia wrappers for the C++ Runner class exposed
via CxxWrap. Runner is an abstract base class providing algorithm execution
control (run, run_for, timeout, stop, etc.) used by FroidurePinBase and other
algorithm classes.
"""

# ============================================================================
# Type aliases
# ============================================================================

"""
    Runner

Abstract class for derived classes that run an algorithm.
  
Many of the classes in Semigroups.jl implementing the algorithms that are the
reason for the existence of this library, are derived from [`Runner`](@ref).
The [`Runner`](@ref) class exists to collect various common tasks required by
such a derived class with a possibly long running [`run!`](@ref).

These common tasks include:
* running for a given amount of time ([`run_for!`](@ref))
* running until a nullary predicate is true ([`run_until!`](@ref))
* checking the status of the algorithm: has it [`started`](@ref)? [`finished`](@ref)? been killed by another thread ([`dead`](@ref))? has it timed out ([`timed_out`](@ref))? has it [`stopped`](@ref) for any reason?
* permit the function [`run!`](@ref) to be killed from another thread ([`kill!`](@ref)).
"""
const Runner = LibSemigroups.Runner

"""
    RunnerState

Enum type for the state of a [`Runner`](@ref). Possible values:

- `STATE_NEVER_RUN` - the runner has never been run
- `STATE_RUNNING_TO_FINISH` - running to completion
- `STATE_RUNNING_FOR` - running for a bounded duration
- `STATE_RUNNING_UNTIL` - running until a predicate is satisfied
- `STATE_TIMED_OUT` - the last `run_for!` call timed out
- `STATE_STOPPED_BY_PREDICATE` - the last `run_until` call was stopped
- `STATE_NOT_RUNNING` - the runner is not currently running
- `STATE_DEAD` - the runner was killed
"""
const RunnerState = LibSemigroups.state

const STATE_NEVER_RUN = LibSemigroups.state_never_run
const STATE_RUNNING_TO_FINISH = LibSemigroups.state_running_to_finish
const STATE_RUNNING_FOR = LibSemigroups.state_running_for
const STATE_RUNNING_UNTIL = LibSemigroups.state_running_until
const STATE_TIMED_OUT = LibSemigroups.state_timed_out
const STATE_STOPPED_BY_PREDICATE = LibSemigroups.state_stopped_by_predicate
const STATE_NOT_RUNNING = LibSemigroups.state_not_running
const STATE_DEAD = LibSemigroups.state_dead

# ============================================================================
# Core algorithm control
# ============================================================================

"""
    run!(r::Runner)

Run until [`finished`](@ref).

Run the main algorithm implemented by a derived class of [`Runner`](@ref).
"""
run!(r::Runner) = LibSemigroups.run!(r)

"""
    run_for!(r::Runner, t::TimePeriod)

Run for a specified amount of time.

For this to work it is necessary to periodically check if
[`timed_out`](@ref) returns `true`, and to stop if it is, in the
[`run!`](@ref) method of any subtype of [`Runner`](@ref).

# Arguments
- `t::TimePeriod`:  the duration to run for.

# Examples
```julia
run_for!(r, Second(1))
run_for!(r, Millisecond(500))
```
"""
function run_for!(r::Runner, t::TimePeriod)
    ns = convert(Nanosecond, t)
    Dates.value(ns) >= 0 ||
        throw(ArgumentError("run_for! requires a non-negative duration, got $t"))
    LibSemigroups.run_for!(r, Int64(Dates.value(ns)))
end

# Each native call borrows its own context, including when another runner's
# predicate calls stopped_by_predicate(r). Status is 0 for continue, 1 for
# stop or 2 for failure, since a thrown value can itself be nothing.
mutable struct _RunUntilContext{F}
    predicate::F
    status::UInt8
    exception::Any
end

# A static callback works on platforms without closure trampolines. No Julia
# exception may escape through C++. See deps/src/runner.cpp for the byte codes.
function _run_until_callback(ctx::_RunUntilContext)
    ctx.status == 0x00 || return ctx.status
    try
        # Some algorithms poll again after stopping to finalize their state.
        # Once any poll requests a stop, never call the user predicate again.
        if ctx.predicate()::Bool && ctx.status == 0x00
            ctx.status = 0x01
        end
    catch err
        # A nested status query may already have recorded the first failure.
        if ctx.status != 0x02
            ctx.exception = err
            ctx.status = 0x02
        end
    end
    return ctx.status
end

function run_until!(f, r::Runner)
    ctx = _RunUntilContext(f, 0x00, nothing)
    callback = @safe_cfunction(_run_until_callback, Cuchar, (Any,))
    GC.@preserve r ctx callback LibSemigroups.run_until!(r, callback, ctx)
    ctx.status == 0x02 && throw(ctx.exception)
    # FroidurePin can only recognize completion once run_impl has exited.
    r isa LibSemigroups.FroidurePinBase && finished(r)
    return nothing
end

"""
    run_until!(r::Runner, f)
    run_until!(f, r::Runner)

Run until `f()` returns `true` or the algorithm finishes. Returns `nothing`.

The predicate must return a `Bool`. If it throws, the original exception is
raised after the native call exits. If the first check returns `true` or
throws, the runner does not start.

The algorithm determines how often it checks the predicate. After it first
returns `true`, the same run won't call it again. Status queries
such as [`stopped_by_predicate`](@ref) can also call it. Inspect current
progress only, and avoid starting another computation on the same runner.

Supports do-block syntax:

```julia
run_until!(r) do
    some_condition(r)
end
```
"""
run_until!(r::Runner, f) = run_until!(f, r)

# Predicates can be callable structs, so both argument orders match two runners.
_two_runners_error() = throw(ArgumentError("run_until! needs a runner and a predicate"))
run_until!(::Runner, ::Runner) = _two_runners_error()

"""
    init!(r::Runner) -> Runner

Initialize an existing Runner object.

This function puts a Runner object back into the same state as if it
had been newly default constructed.

!!! note 
    This function is not thread-safe.

# See also
[`Runner`](@ref)
"""
init!(r::Runner) = LibSemigroups.init!(r)

# ============================================================================
# State queries
# ============================================================================

"""
    finished(r::Runner) -> Bool

Check if [`run!(::Runner)`](@ref) has been run to completion or not.

Returns `true` if [`run!`](@ref) has been run to completion; and `false` if not.

# See also
"""
finished(r::Runner) = LibSemigroups.finished(r)

"""
    Base.success(r::Runner) -> Bool

Check if [`run!`](@ref) has been run to completion successfully.

Returns `true` if [`run!`](@ref) has been run to completion and it was
successful. The default implementation is to just call [`finished`](@ref).

This extends `Base.success` (which checks process exit status) to work with
libsemigroups [`Runner`](@ref) types. 
"""
Base.success(r::Runner) = LibSemigroups.success(r)

"""
    started(r::Runner) -> Bool

Check if [`run!`](@ref) has been called at least once before.

Returns `true` if [`run!`](@ref) has started to run (it can be running or
not).

# See also
[`finished`](@ref)
"""
started(r::Runner) = LibSemigroups.started(r)

"""
    running(r::Runner) -> Bool

Check if currently running.

Returns `true` if [`run!`](@ref) is in the process of running and `false` it is
not.

# See also
[`finished`](@ref)
"""
running(r::Runner) = LibSemigroups.running(r)

"""
    timed_out(r::Runner) -> Bool

Check if the amount of time passed to [`run_for!`](@ref) has elapsed.

# See also
[`run_for!(::Runner, ::TimePeriod)`](@ref)
"""
timed_out(r::Runner) = LibSemigroups.timed_out(r)

"""
    stopped(r::Runner) -> Bool

Check if the runner is stopped.

This function can be used to check whether or not [`run!`](@ref) has been
stopped for whatever reason. In other words, it checks if
[`timed_out`](@ref), [`finished`](@ref), or [`dead`](@ref).
"""
stopped(r::Runner) = LibSemigroups.stopped(r)

"""
    dead(r::Runner) -> Bool

Check if the runner is dead.

This function can be used to check if we should terminate [`run!`](@ref)
because it has been killed by another thread.

# See also
[`kill!`](@ref)
"""
dead(r::Runner) = LibSemigroups.dead(r)

"""
    stopped_by_predicate(r::Runner) -> Bool

Check if the runner was stopped, or should stop, because of
the argument last passed to [`run_until!`](@ref).

If `r` is running, then the nullary predicate is called and its
return value is returned. If `r` is not running, then `true` is
returned if and only if the last time `r` was running it was
stopped by a call to the nullary predicate passed to [`run_until!`](@ref).
"""
stopped_by_predicate(r::Runner) = LibSemigroups.stopped_by_predicate(r)

"""
    running_for(r::Runner) -> Bool

Check if the runner is currently running for a particular length
of time.

If the Runner is currently running because its member function
[`run_for!`](@ref) has been invoked, then this function returns `true`.
Otherwise, `false` is returned.
"""
running_for(r::Runner) = LibSemigroups.running_for(r)

"""
    running_for_how_long(r::Runner) -> Nanosecond

Return the duration of the most recent [`run_for!`](@ref) call as a
`Dates.Nanosecond` period.
"""
running_for_how_long(r::Runner) = Nanosecond(LibSemigroups.running_for_how_long(r))

"""
    running_until(r::Runner) -> Bool

Check if the runner is currently running until a nullary
predicate returns `true`.

If the Runner is currently running because its member function
[`run_until!`](@ref) has been invoked, then this function returns `true`.
Otherwise, `false` is returned.
"""
running_until(r::Runner) = LibSemigroups.running_until(r)

"""
    current_state(r::Runner) -> RunnerState

Return the current state.

Returns the current state of the [`Runner`](@ref) as given by [`state`](@ref).
"""
current_state(r::Runner) = LibSemigroups.current_state(r)

# ============================================================================
# Control
# ============================================================================

"""
    kill!(r::Runner)

Stop [`run!`](@ref) from running (thread-safe).

This function can be used to terminate [`run!`](@ref) from another thread.
After [`kill!`](@ref) has been called the Runner may no longer be in a valid
state, but will return `true` from [`dead`](@ref) .

# See also
[`finished`](@ref)
"""
kill!(r::Runner) = LibSemigroups.kill!(r)

# ============================================================================
# Reporting
# ============================================================================

"""
    report_why_we_stopped(r::Runner)

Report why [`run!`](@ref) stopped.

Reports whether [`run!`](@ref) was stopped because it is [`finished`](@ref),
[`timed_out`](@ref), or [`dead`](@ref).
"""
report_why_we_stopped(r::Runner) = LibSemigroups.report_why_we_stopped(r)

"""
    string_why_we_stopped(r::Runner) -> String

Return a human-readable string describing why the algorithm stopped.
"""
string_why_we_stopped(r::Runner) = LibSemigroups.string_why_we_stopped(r)
