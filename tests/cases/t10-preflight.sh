# shellcheck shell=bash
register T10 "preflight refusals: root, Play-Store build, 32-bit arch (simulated), not Termux" default
test_T10() {
	require_product || return 1
	need_base || return 1
	local rc=0 img=${CCT_TEST_NONTERMUX_IMAGE:-public.ecr.aws/docker/library/debian:stable-slim} out name
	hdr "root (uid 0)"
	ctr_run -n root -R -F "$BASE_IMAGE" t10-root.sh || rc=1
	hdr "Play-Store build, unsupported arch"
	ctr_run -n refusals "$BASE_IMAGE" t10-refusals.sh || rc=1
	hdr "not Termux ($img)"
	out=$T_OUT/not-termux
	mkdir -p "$out"
	name=tests-$RUN_ID-t10-nontermux
	docker image inspect "$img" >/dev/null 2>&1 || docker pull "$img" >/dev/null 2>&1
	docker run --rm --name "$name" --user 1000:1000 -e HOME=/tmp -v "$REPO_DIR:/repo:ro" "$img" \
		bash /repo/install.sh </dev/null >"$out/install.log" 2>&1
	local r=$?
	sed 's/^/      | /' "$out/install.log" | tail -8
	if [ "$r" != 0 ]; then h_ok "install.sh refuses outside Termux (rc=$r)"; else h_fail "install.sh did not refuse outside Termux"; rc=1; fi
	if grep -q 'claude.ai/install.sh' "$out/install.log"; then h_ok "refusal points to https://claude.ai/install.sh"; else
		h_fail "refusal does not mention claude.ai/install.sh"; rc=1; fi
	return $rc
}
