# Copyright (c) 2026, James W. Swent
#
# Distributed under the terms of the GPL license version 3.
#
# The full license is in the file LICENSE, distributed with this software.

using Test, Aqua, Semigroups

@testset "Package quality" begin
    # The wrapper JLL must remain unloaded when native sources select a local build.
    ignored_deps =
        Semigroups._libsemigroups_julia_source() == "dev/local" ?
        [:libsemigroups_julia_jll] : Symbol[]
    Aqua.test_all(
        Semigroups;
        # Check the Julia-facing methods without recursing into generated bindings.
        ambiguities = (recursive = false,),
        stale_deps = (ignore = ignored_deps,),
    )
end
