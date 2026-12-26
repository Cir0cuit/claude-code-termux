# shellcheck shell=bash
register T21 "claude-termux: use/rollback of versions on the device, prune and status sizes, dns, report, self-update --check" default
test_T21() {
	need_installed || return 1
	local out=$T_OUT/dns rc=0 pid i
	mkdir -p "$out"
	python3 -I "$TESTS_DIR/lib/dns_server.py" "$out" >"$out/log" 2>&1 &
	pid=$!
	for i in $(seq 50); do [ -s "$out/port" ] && break; sleep 0.1; done
	[ -s "$out/port" ] || { h_fail "the test DNS server did not start"; return 1; }
	ctr_run -n manage -e "CCT_DNS_ADDR=$GW" -e "CCT_DNS_PORT=$(cat "$out/port")" "$INSTALLED_IMAGE" t21-manage.sh || rc=1
	kill "$pid" 2>/dev/null
	wait "$pid" 2>/dev/null
	return $rc
}
