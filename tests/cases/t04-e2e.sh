# shellcheck shell=bash
register T04 "default-arguments e2e vs mock API in phone env (grep/find/rg functions, shebangs, hooks, nested claude) + --tools Grep/Glob variant" default
test_T04() {
	need_installed || return 1
	local rc=0
	hdr "default arguments (no --tools)"
	run_e2e default "$INSTALLED_IMAGE" "$TESTS_DIR/scenarios/default-search.json" || rc=1
	t04_post_checks "$T_OUT/default" || rc=1
	hdr "--tools Bash,Read,Write,Edit,Grep,Glob"
	run_e2e tools "$INSTALLED_IMAGE" "$TESTS_DIR/scenarios/tools-search.json" -- \
		"E2E_ARGS=--output-format stream-json --verbose --dangerously-skip-permissions --tools Bash,Read,Write,Edit,Grep,Glob" || rc=1
	return $rc
}
# extra assertions on a default-search run directory
t04_post_checks() {
	local d=$1
	h_check "PreToolUse hook (#!/usr/bin/env bash script) ran" grep -q 'hook-ran' "$d/post.log"
	h_check "Bash snapshot shadows grep/find/rg with functions (default mode, F4)" \
		grep -q 'grep:function find:function rg:function' "$d/results.jsonl"
}
