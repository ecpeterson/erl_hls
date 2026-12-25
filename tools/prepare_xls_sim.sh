#!/usr/bin/env bash
set -euo pipefail

stage=${1:?usage: prepare_xls_sim.sh STAGE}
project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

mkdir -p "$stage"
stage=$(cd "$stage" && pwd)
cd "$project_root"

rebar3 as test compile
bash tools/stage_host_sources.sh "$stage"
build_ebins=(
    "$project_root/_build/test/lib/hls_core/ebin"
    "$project_root/_build/test/lib/hls_runtime/ebin"
    "$project_root/_build/test/lib/hls_compile/ebin"
    "$project_root/_build/test/lib/hls_fabric/ebin"
    "$project_root/_build/test/lib/hls_target/ebin"
    "$project_root/_build/test/lib/erl_hls/ebin"
)

ERL_HLS_REGSVC_X="$stage/regsvc.x" \
ERL_HLS_ORDERED_EGRESS_ACTOR_X="$stage/ordered_egress_actor.x" \
ERL_HLS_ORDERED_EGRESS_TOPOLOGY_X="$stage/ordered_egress_topology.x" \
ERL_HLS_CASE_FIXTURE_X="$stage/xls_case_fixture.x" \
ERL_HLS_COMPANION_FIXTURE_X="$stage/hls_companion_gs_fixture.x" \
ERL_HLS_NUMERIC_TEST_X="$stage/hls_numeric_test.x" \
ERL_HLS_SHORT_CIRCUIT_TEST_X="$stage/xls_short_circuit_test.x" \
erl \
    -noshell \
    -pa "${build_ebins[@]}" \
    -pa "$project_root/_build/test/lib/erl_hls/test" \
    -eval '
        Regsvc = xls_parse:to_xls("apps/erl_hls/src/examples/regsvc/regsvc.erl"),
        CaseFixture = xls_parse:to_xls(
            "apps/erl_hls/test_data/xls_case_fixture.erl"
        ),
        ok = file:write_file(os:getenv("ERL_HLS_NUMERIC_TEST_X"),
            hls_numeric_dslx:to_dslx()),
        ok = file:write_file(os:getenv("ERL_HLS_SHORT_CIRCUIT_TEST_X"),
            xls_short_circuit_dslx:to_dslx()),
        CompanionFixture = xls_parse:to_xls(
            "apps/erl_hls/test_data/hls_companion_gs_fixture.erl"
        ),
        OrderedEgressActor = xls_parse:to_xls(
            "apps/erl_hls/test/ordered_egress_actor.erl"
        ),
        OrderedEgressTopology = ordered_egress_topology:to_dslx(),
        ok = file:write_file(os:getenv("ERL_HLS_REGSVC_X"), Regsvc),
        ok = file:write_file(
            os:getenv("ERL_HLS_CASE_FIXTURE_X"),
            CaseFixture
        ),
        ok = file:write_file(
            os:getenv("ERL_HLS_COMPANION_FIXTURE_X"),
            CompanionFixture
        ),
        ok = file:write_file(
            os:getenv("ERL_HLS_ORDERED_EGRESS_ACTOR_X"),
            OrderedEgressActor
        ),
        ok = file:write_file(
            os:getenv("ERL_HLS_ORDERED_EGRESS_TOPOLOGY_X"),
            OrderedEgressTopology
        ),
        halt().
    '

cp "$project_root"/apps/hls_compile/priv/xls/lib/*.x "$stage/"
cp "$project_root/apps/erl_hls/test_data/hls_companion_provider.x" "$stage/hls_companion_provider.x"
cp "$project_root/apps/erl_hls/src/examples/regsvc/regsvc_core_adapter.v" \
    "$stage/regsvc_core_adapter.v"
cp "$project_root/apps/erl_hls/src/examples/regsvc/regsvc_debug_top.v" \
    "$stage/regsvc_debug_top.v"
cp "$project_root/apps/hls_target/priv/rtl/hls_1r1w_ram.v" "$stage/hls_1r1w_ram.v"
cp "$project_root"/apps/hls_fabric/priv/rtl/fabric/*.v "$stage/"
cp "$project_root/apps/hls_fabric/priv/xls/fabric/hls_fabric_router.x" \
    "$stage/hls_fabric_router.x"
cp "$project_root/apps/hls_fabric/priv/xls/fabric/hls_fence.x" "$stage/hls_fence.x"
cp "$project_root/apps/hls_fabric/priv/xls/fabric/hls_spatial_router.x" \
    "$stage/hls_spatial_router.x"
cp "$project_root/apps/hls_target/priv/xls/debug/hls_debug_types.x" \
    "$stage/hls_debug_types.x"
cp "$project_root/apps/hls_target/priv/xls/debug/hls_debug_trace.x" \
    "$stage/hls_debug_trace.x"
cp "$project_root/apps/hls_target/priv/xls/debug/hls_debug_framing.x" "$stage/hls_debug_framing.x"
cp "$project_root/apps/hls_target/priv/xls/debug/hls_debug_observer.x" \
    "$stage/hls_debug_observer.x"
cp "$project_root/apps/hls_target/priv/xls/debug/hls_debug_server.x" \
    "$stage/hls_debug_server.x"
cp "$project_root/apps/hls_target/priv/rtl/debug/hls_debug_tap.v" \
    "$stage/hls_debug_tap.v"
cp "$project_root/apps/hls_target/priv/rtl/debug/hls_debug_monitor.v" \
    "$stage/hls_debug_monitor.v"
cp "$project_root/apps/hls_target/priv/rtl/debug/hls_trace_store.v" \
    "$stage/hls_trace_store.v"
cp "$project_root/apps/erl_hls/test/rtl/debug/hls_debug_tap_tb.sv" \
    "$stage/hls_debug_tap_tb.sv"
cp "$project_root/apps/erl_hls/test/rtl/regsvc_fabric_fixture.sv" \
    "$stage/regsvc_fabric_fixture.sv"
cp "$project_root/apps/erl_hls/test/rtl/regsvc_pair_tb.sv" "$stage/regsvc_pair_tb.sv"
cp "$project_root/apps/erl_hls/test/rtl/regsvc_bridge_tb.sv" "$stage/regsvc_bridge_tb.sv"
cp "$project_root/apps/erl_hls/test/rtl/debug/hls_trace_store_tb.sv" \
    "$stage/hls_trace_store_tb.sv"
cp "$project_root/apps/erl_hls/test/rtl/hls_fabric_host_tx_tb.sv" \
    "$stage/hls_fabric_host_tx_tb.sv"
cp "$project_root/apps/erl_hls/test/rtl/ordered_egress_topology_tb.sv" \
    "$stage/ordered_egress_topology_tb.sv"
cp "$project_root/apps/erl_hls/test/rtl/xls_sim_bridge.c" "$stage/xls_sim_bridge.c"
cp "$project_root/apps/erl_hls/test/rtl/xls_sim_axis.h" "$stage/xls_sim_axis.h"
cp "$project_root/apps/erl_hls/test/rtl/debug/hls_debug_server_tb.sv" "$stage/hls_debug_server_tb.sv"

for helper in compile_xls.py; do
    cp "$project_root/tools/erl_hls_tools/$helper" "$stage/$helper"
done
