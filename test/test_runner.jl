# Copyright (c) 2026, James W. Swent
#
# Distributed under the terms of the GPL license version 3.
#
# The full license is in the file LICENSE, distributed with this software.

"""
test_runner.jl - Tests for Runner base class bindings

Runner is abstract. Exercise its callback interface through concrete
algorithms and the high-level FroidurePin wrapper.
"""

using Dates: TimePeriod

@testset "Runner type aliases" begin
    @test Runner === Semigroups.LibSemigroups.Runner
    @test RunnerState === Semigroups.LibSemigroups.state
end

@testset "RunnerState constants" begin
    # All state constants are accessible and have the right type
    states = [
        STATE_NEVER_RUN,
        STATE_RUNNING_TO_FINISH,
        STATE_RUNNING_FOR,
        STATE_RUNNING_UNTIL,
        STATE_TIMED_OUT,
        STATE_STOPPED_BY_PREDICATE,
        STATE_NOT_RUNNING,
        STATE_DEAD,
    ]

    for s in states
        @test s isa RunnerState
    end

    # All state constants are distinct
    for i in eachindex(states), j in eachindex(states)
        if i != j
            @test states[i] != states[j]
        end
    end
end

@testset "Runner method definitions" begin
    # Verify that each wrapper function is defined with the correct
    # signature dispatching on Runner
    @test hasmethod(run!, Tuple{Runner})
    @test hasmethod(run_for!, Tuple{Runner,TimePeriod})
    @test hasmethod(run_until!, Tuple{Function,Runner})
    @test hasmethod(run_until!, Tuple{Runner,Function})
    @test hasmethod(init!, Tuple{Runner})
    @test hasmethod(kill!, Tuple{Runner})

    @test hasmethod(finished, Tuple{Runner})
    @test hasmethod(success, Tuple{Runner})
    @test hasmethod(started, Tuple{Runner})
    @test hasmethod(running, Tuple{Runner})
    @test hasmethod(timed_out, Tuple{Runner})
    @test hasmethod(stopped, Tuple{Runner})
    @test hasmethod(dead, Tuple{Runner})
    @test hasmethod(stopped_by_predicate, Tuple{Runner})
    @test hasmethod(running_for, Tuple{Runner})
    @test hasmethod(running_for_how_long, Tuple{Runner})
    @test hasmethod(running_until, Tuple{Runner})
    @test hasmethod(current_state, Tuple{Runner})

    @test hasmethod(report_why_we_stopped, Tuple{Runner})
    @test hasmethod(string_why_we_stopped, Tuple{Runner})
end

mutable struct _StopOnSecondCall
    calls::Int
end
(p::_StopOnSecondCall)() = (p.calls += 1) == 2

ReportGuard(false) do
    function make_kb()
        p = Presentation()
        set_alphabet!(p, 2)
        add_rule!(p, [1, 2, 1], [2, 1, 2])
        return max_rules!(KnuthBendix(twosided, p), 100)
    end
    make_fp() = FroidurePin(Transf([2, 1, 3]), Transf([2, 3, 1]))

    @testset "run_until! with Julia predicates" begin
        kb = make_kb()
        predicate = _StopOnSecondCall(0)
        @test run_until!(kb, predicate) === nothing
        @test predicate.calls == 2
        @test stopped_by_predicate(kb)
        @test !finished(kb)

        fp = make_fp()
        limit = current_size(fp) + 1
        result = run_until!(fp) do
            current_size(fp) >= limit
        end
        @test result === fp
        @test current_size(fp) >= limit
        @test stopped_by_predicate(fp)
        @test !finished(fp)
        @test run_until!(() -> false, fp) === fp
        # finished(fp) can update the state, so check the reason first.
        @test !stopped_by_predicate(fp)
        @test finished(fp)
        @test length(fp) == 6
        @test run_until!(fp, () -> error("already finished")) === fp

        matrix_fp = FroidurePin(BMat8([[0, 1], [1, 0]]))
        @test run_until!(matrix_fp, () -> true) === matrix_fp
        @test !started(matrix_fp)

        p = Presentation()
        set_alphabet!(p, 2)
        add_rule!(p, [1, 1, 1], [1])
        add_rule!(p, [2, 2, 2, 2], [2])
        add_rule!(p, [1, 2, 1, 2], [1, 1])
        tc = ToddCoxeter(twosided, p)
        # Todd-Coxeter polls again during cleanup. A one-shot stop must
        # not let it mark an incomplete enumeration as finished.
        stop = _StopOnSecondCall(0)
        @test run_until!(stop, tc) === nothing
        @test stop.calls == 2
        @test stopped_by_predicate(tc)
        @test !finished(tc)
        @test number_of_classes(tc) == 27

        k = Kambites(twosided, p)
        @test run_until!(() -> false, k) === nothing
        @test finished(k)
    end

    @testset "run_until! preserves the original predicate failure" begin
        for make in (make_kb, make_fp), fail_at in (1, 2)
            r = make()
            calls = Ref(0)
            failure = ArgumentError("predicate failed")
            caught = try
                run_until!(r) do
                    calls[] += 1
                    calls[] == fail_at && throw(failure)
                    false
                end
            catch err
                err
            end
            @test caught === failure
            @test current_state(r) == (fail_at == 1 ? STATE_NEVER_RUN : STATE_NOT_RUNNING)
            @test !running(r)
            @test !stopped_by_predicate(r)
            @test calls[] == fail_at
            # A subsequent call must use a fresh predicate.
            next = _StopOnSecondCall(0)
            run_until!(r, next)
            @test next.calls > 0
            @test calls[] == fail_at
        end

        @test_throws TypeError run_until!(() -> 1, make_kb())
        @test_throws InterruptException run_until!(
            () -> throw(InterruptException()),
            make_fp(),
        )
        # A thrown value can be nothing. A successful call would return fp.
        caught = try
            run_until!(() -> throw(nothing), make_fp())
        catch err
            err
        end
        @test caught === nothing
    end

    @testset "FroidurePin failure while adding a batch of elements" begin
        # A cycle, a transposition and a rank-three map generate T_4.
        fp = FroidurePin(Transf([2, 3, 4, 1]), Transf([2, 1, 3, 4]), Transf([1, 2, 3, 3]))
        failure = ArgumentError("predicate failed within a batch")
        caught = try
            run_until!(fp) do
                current_size(fp) >= 13 && throw(failure)
                false
            end
        catch err
            err
        end
        @test caught === failure
        @test !stopped_by_predicate(fp)
        @test !running(fp)
        n = current_size(fp)
        left = number_of_nodes(current_left_cayley_graph(fp))
        right = number_of_nodes(current_right_cayley_graph(fp))
        @test left == right == n
        # Only resume if both graphs have room for all known elements.
        if left == right == n
            run!(fp)
            @test length(fp) == 4^4
            @test number_of_nodes(left_cayley_graph(fp)) == 4^4
            @test number_of_nodes(right_cayley_graph(fp)) == 4^4
        end
    end

    @testset "run_until! identifies the predicate by runner" begin
        outer = make_fp()
        inner = make_kb()
        checking = Ref(false)
        inner_calls = Ref(0)
        observed = Bool[]
        run_until!(outer) do
            # The queries below call this predicate again while it is active.
            checking[] && return false
            running_until(outer) || return false
            isempty(observed) || return true
            checking[] = true
            run_until!(inner) do
                inner_calls[] += 1
                if inner_calls[] == 1
                    GC.gc()
                    push!(observed, stopped_by_predicate(outer))
                end
                true
            end
            push!(observed, fetch(@async stopped_by_predicate(outer)))
            checking[] = false
            true
        end
        @test inner_calls[] == 1
        @test observed == [false, false]
        @test stopped_by_predicate(outer)
    end
end
