# shellcheck shell=bash
# Host-side helpers for tests/run.sh (sourced). Needs: bash, docker, python3 (stdlib), curl, sha256sum.
#
# Globals set by run.sh before sourcing: TESTS_DIR REPO_DIR
# Globals provided here: RUN_ID RUN_OUT ARCH KEEP CACHE_DIR OLD NEW MIRROR_URL GW ...

T_PREFIX=/data/data/com.termux/files/usr
UPSTREAM_BASE=${CCT_TEST_UPSTREAM:-https://downloads.claude.ai/claude-code-releases}
IMAGE_BASE=${CCT_TEST_IMAGE_BASE:-termux/termux-docker}
PHONE_FS=${CCT_TEST_PHONE_FS:-1}
PHONE_ENV=${CCT_TEST_PHONE_ENV:-1}
FALLBACK_OLD=2.1.330
FALLBACK_NEW=2.1.333

say()  { printf '%s\n' "$*"; }
hdr()  { printf '\n## %s\n' "$*"; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
die()  { printf 'tests: %s\n' "$*" >&2; exit 2; }

# ---- host-side assertions (used inside test functions; they print the same ok/FAIL format as the container lib)
H_FAILS=0
h_ok()   { printf '  ok   - %s\n' "$*"; }
h_fail() { printf '  FAIL - %s\n' "$*"; H_FAILS=$((H_FAILS + 1)); }
h_check() { local d=$1; shift; if "$@"; then h_ok "$d"; else h_fail "$d"; fi; }

platform_of() { case "$1" in x86_64) echo linux-x64;; aarch64) echo linux-arm64;; *) return 1;; esac; }
docker_platform_of() { case "$1" in x86_64) echo linux/amd64;; aarch64) echo linux/arm64;; esac; }
pristine_image() { echo "$IMAGE_BASE:$1"; }

host_curl() {
	local -a ca=()
	[ -n "${CCT_TEST_CA_BUNDLE:-}" ] && ca=(--cacert "$CCT_TEST_CA_BUNDLE")
	curl -fsSL --retry 3 --retry-delay 2 "${ca[@]}" "$@"
}

valid_version() { [[ $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.+_-]+)?$ ]]; }

# ---- versions ------------------------------------------------------------------------------------------------
# OLD/NEW pair for install/update tests. CCT_TEST_VERSIONS="OLD NEW" (or OLD,NEW) wins. Otherwise NEW is the
# upstream "latest" whenever it is known: Claude's own commands cannot be pointed at the local mirror and go to
# the real "latest" (`claude update` in T02, and the `claude install` that ends a bare `install.sh` in T01, which
# downloads the real latest if the mirror's "latest" is older). OLD is the upstream "stable" if it is older than
# NEW, else 2.1.330 (stable == latest happens). Upstream unreachable: 2.1.330/2.1.333.
version_older() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$1" ]; }
resolve_versions() {
	local s l
	if [ -n "${CCT_TEST_VERSIONS:-}" ]; then
		read -r OLD NEW <<<"${CCT_TEST_VERSIONS//,/ }"
		valid_version "${OLD:-}" && valid_version "${NEW:-}" || die "bad CCT_TEST_VERSIONS='$CCT_TEST_VERSIONS'"
		UPSTREAM_LATEST=$(host_curl --max-time 20 "$UPSTREAM_BASE/latest" 2>/dev/null) || UPSTREAM_LATEST=
		UPSTREAM_STABLE=$(host_curl --max-time 20 "$UPSTREAM_BASE/stable" 2>/dev/null) || UPSTREAM_STABLE=
	else
		s=$(host_curl --max-time 20 "$UPSTREAM_BASE/stable" 2>/dev/null) || s=
		l=$(host_curl --max-time 20 "$UPSTREAM_BASE/latest" 2>/dev/null) || l=
		UPSTREAM_LATEST=$l UPSTREAM_STABLE=$s
		if valid_version "$s" && valid_version "$l" && version_older "$s" "$l"; then
			OLD=$s NEW=$l
		elif valid_version "$l" && version_older "$FALLBACK_OLD" "$l"; then
			OLD=$FALLBACK_OLD NEW=$l
		else
			OLD=$FALLBACK_OLD NEW=$FALLBACK_NEW
		fi
	fi
	valid_version "${UPSTREAM_LATEST:-}" || UPSTREAM_LATEST=
	valid_version "${UPSTREAM_STABLE:-}" || UPSTREAM_STABLE=
	if [ -n "$UPSTREAM_LATEST" ] && [ "$NEW" != "$UPSTREAM_LATEST" ]; then
		warn "NEW=$NEW is not the upstream latest ($UPSTREAM_LATEST): tests that let Claude talk to the real release server (T01, T02, T13) will see $UPSTREAM_LATEST"
	fi
	export OLD NEW UPSTREAM_LATEST UPSTREAM_STABLE
}

# ---- local release mirror -------------------------------------------------------------------------------------
# Finds a release file in CCT_TEST_CACHE (flat "claude-<v>-<plat>" + "manifest-<v>.json", or mirror layout
# "<v>/manifest.json" + "<v>/<plat>/claude"), then in tests/.cache/downloads; downloads (and verifies) if missing.
cache_find_manifest() {
	local v=$1 c=${CCT_TEST_CACHE:-} f
	for f in ${c:+"$c/$v/manifest.json" "$c/manifest-$v.json"} "$CACHE_DIR/downloads/manifest-$v.json"; do
		[ -s "$f" ] && { readlink -f "$f"; return 0; }
	done
	return 1
}
cache_find_binary() {
	local v=$1 p=$2 c=${CCT_TEST_CACHE:-} f
	for f in ${c:+"$c/$v/$p/claude" "$c/claude-$v-$p"} "$CACHE_DIR/downloads/claude-$v-$p"; do
		[ -s "$f" ] && { readlink -f "$f"; return 0; }
	done
	return 1
}
manifest_field() { # manifest platform field(checksum|size)
	python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["platforms"][sys.argv[2]][sys.argv[3]])' "$1" "$2" "$3"
}
ensure_release() { # version platform -> prints nothing; fails if unavailable
	local v=$1 p=$2 m b sum tmp
	mkdir -p "$CACHE_DIR/downloads"
	if ! m=$(cache_find_manifest "$v"); then
		say "downloading manifest $v"
		host_curl --max-time 60 -o "$CACHE_DIR/downloads/manifest-$v.json.part" "$UPSTREAM_BASE/$v/manifest.json" &&
			mv "$CACHE_DIR/downloads/manifest-$v.json.part" "$CACHE_DIR/downloads/manifest-$v.json" ||
			{ warn "cannot download manifest $v"; return 1; }
		m=$CACHE_DIR/downloads/manifest-$v.json
	fi
	if ! b=$(cache_find_binary "$v" "$p"); then
		say "downloading claude $v $p (~400 MB, cached in $CACHE_DIR/downloads)"
		tmp=$CACHE_DIR/downloads/claude-$v-$p.part
		host_curl -C - -o "$tmp" "$UPSTREAM_BASE/$v/$p/claude" || { warn "download failed: $v $p"; return 1; }
		sum=$(manifest_field "$m" "$p" checksum) || return 1
		[ "$(sha256sum "$tmp" | cut -d' ' -f1)" = "$sum" ] || { warn "checksum mismatch: $v $p"; rm -f "$tmp"; return 1; }
		chmod 755 "$tmp" && mv "$tmp" "$CACHE_DIR/downloads/claude-$v-$p"
		b=$CACHE_DIR/downloads/claude-$v-$p
	fi
	mkdir -p "$MIRROR_DIR/$v/$p"
	cp -f "$m" "$MIRROR_DIR/$v/manifest.json"
	ln -sfn "$b" "$MIRROR_DIR/$v/$p/claude"
}
# ---- zstd artefacts (what phones download: zstd is in the Termux bootstrap) -----------------------------------
# Per version and platform the mirror serves <v>/<p>/claude.zst and <v>/manifest.zst.json in the upstream shape
# ({"version", "platforms": {<p>: {"binary": "claude.zst", "checksum", "size"}}}). Source, in this order:
# CCT_TEST_CACHE (flat "claude-<v>-<p>.zst" + "manifest.zst-<v>.json", or mirror layout), tests/.cache/downloads
# (claude-<v>-<p>.zst + zst-<v>-<p>.json = the platform entry), compressed here with the host's zstd, else
# downloaded from upstream (checksum-verified). CCT_TEST_ZST=0 disables the compressed artefacts.
zst_entry_valid() { python3 -I -c 'import json,sys; e=json.load(open(sys.argv[1])); assert len(e["checksum"])==64 and int(e["size"])>0' "$1" 2>/dev/null; }
ensure_release_zst() { # version platform -> 0 when $CACHE_DIR/downloads has claude-<v>-<p>.zst + zst-<v>-<p>.json
	local v=$1 p=$2 c=${CCT_TEST_CACHE:-} d=$CACHE_DIR/downloads z m b tmp sum
	z=$d/claude-$v-$p.zst
	m=$d/zst-$v-$p.json
	[ -s "$z" ] && zst_entry_valid "$m" && return 0
	mkdir -p "$d"
	for b in ${c:+"$c/$v/$p/claude.zst:$c/$v/manifest.zst.json" "$c/claude-$v-$p.zst:$c/manifest.zst-$v.json"}; do
		[ -s "${b%%:*}" ] && [ -s "${b#*:}" ] || continue
		python3 -I -c 'import json,sys; e=json.load(open(sys.argv[1]))["platforms"][sys.argv[2]]; json.dump({"checksum":e["checksum"],"size":e["size"]},open(sys.argv[3],"w"))' \
			"${b#*:}" "$p" "$m.part" 2>/dev/null && mv "$m.part" "$m" || continue
		ln -sfn "$(readlink -f "${b%%:*}")" "$z"
		return 0
	done
	if command -v zstd >/dev/null 2>&1 && b=$(cache_find_binary "$v" "$p"); then
		say "compressing claude $v $p with the host's zstd (one-time, cached in $d)"
		if zstd -q -T2 -c -- "$b" >"$z.part" 2>/dev/null; then
			sum=$(sha256sum "$z.part" | cut -d' ' -f1)
			printf '{"checksum": "%s", "size": %s}\n' "$sum" "$(stat -c %s "$z.part")" >"$m"
			mv "$z.part" "$z"
			return 0
		fi
		rm -f "$z.part"
	fi
	say "downloading claude.zst $v $p from upstream (~150 MB, cached in $d)"
	tmp=$d/manifest.zst-$v.json.part
	host_curl --max-time 60 -o "$tmp" "$UPSTREAM_BASE/$v/manifest.zst.json" || { warn "no manifest.zst.json for $v upstream"; rm -f "$tmp"; return 1; }
	python3 -I -c 'import json,sys; e=json.load(open(sys.argv[1]))["platforms"][sys.argv[2]]; json.dump({"checksum":e["checksum"],"size":e["size"]},open(sys.argv[3],"w"))' \
		"$tmp" "$p" "$m.part" 2>/dev/null || { warn "upstream manifest.zst.json of $v has no $p entry"; rm -f "$tmp" "$m.part"; return 1; }
	rm -f "$tmp"
	host_curl -C - -o "$z.part" "$UPSTREAM_BASE/$v/$p/claude.zst" || { warn "download failed: $v $p claude.zst"; rm -f "$m.part"; return 1; }
	sum=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["checksum"])' "$m.part")
	[ "$(sha256sum "$z.part" | cut -d' ' -f1)" = "$sum" ] || { warn "checksum mismatch: $v $p claude.zst"; rm -f "$z.part" "$m.part"; return 1; }
	mv "$m.part" "$m" && mv "$z.part" "$z"
}
# write $MIRROR_DIR/<v>/manifest.zst.json from the platform entries available for v
mirror_write_zst_manifest() { # version platform...
	local v=$1
	shift
	python3 -I - "$v" "$MIRROR_DIR/$v/manifest.zst.json" "$CACHE_DIR/downloads" "$@" <<'PYEOF'
import json, os, sys
v, out, d, plats = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
m = {"version": v, "manifestSignatureEnforcement": "flag", "platforms": {}}
for p in plats:
    e = json.load(open(os.path.join(d, "zst-%s-%s.json" % (v, p))))
    m["platforms"][p] = {"binary": "claude.zst", "checksum": e["checksum"], "size": int(e["size"])}
json.dump(m, open(out, "w"), indent=2)
PYEOF
}

# mirror_prepare arch...  (builds $MIRROR_DIR: latest=NEW, stable=OLD, both versions for each arch, plain + zst)
mirror_prepare() {
	local a p v
	local -A zplats=()
	mkdir -p "$MIRROR_DIR"
	for a in "$@"; do
		p=$(platform_of "$a")
		for v in "$OLD" "$NEW"; do
			[ -e "$MIRROR_DIR/$v/$p/claude" ] || ensure_release "$v" "$p" || return 1
			[ "${CCT_TEST_ZST:-1}" = 1 ] || continue
			if ensure_release_zst "$v" "$p"; then
				ln -sfn "$(readlink -f "$CACHE_DIR/downloads/claude-$v-$p.zst")" "$MIRROR_DIR/$v/$p/claude.zst"
				zplats[$v]="${zplats[$v]:-} $p"
			else
				warn "no claude.zst for $v $p: installs from the mirror take the uncompressed path (compressed-path checks SKIP)"
			fi
		done
	done
	for v in "${!zplats[@]}"; do
		# shellcheck disable=SC2086 # list of platform names
		mirror_write_zst_manifest "$v" ${zplats[$v]} || return 1
	done
	printf '%s\n' "$NEW" >"$MIRROR_DIR/latest"
	printf '%s\n' "$OLD" >"$MIRROR_DIR/stable"
}
# arm / clear a fault of the mirror from the host (containers use curl "$CCT_MIRROR/__fault?...")
mirror_fault_clear() { host_curl --max-time 5 "http://127.0.0.1:$MIRROR_PORT/__fault?clear=1" >/dev/null 2>&1; }

# ---- fake "Claude" binaries (tests/fixtures/fake.c) ------------------------------------------------------------
# fakes_build arch... -> $FAKES_ROOT/<arch>/<name>, mounted at /fakes in every container (ctr_run). Cached in
# tests/.cache/fakes/<hash of fake.c + compiler>/. A missing cross compiler is not an error: the tests that need
# the fakes SKIP those sub-checks with a visible note (CCT_FAKES_NOTE).
FAKE_SPECS=(
	"segv:1:99.0.8" "initcrash:2:99.0.4" "rgsigsys:3:99.0.3" "wrongver:5:99.0.9" "hang:6:99.0.6"
	"spawncrash:7:99.0.5" "selfkill:8:99.0.7" "good-99.0.6:4:99.0.6"
	"good-90.0.1:4:90.0.1" "good-90.0.2:4:90.0.2" "good-90.0.3:4:90.0.3" "good-90.0.4:4:90.0.4"
	"good-91.0.1:4:91.0.1" "good-91.0.2:4:91.0.2" "good-91.0.3:4:91.0.3"
	"good-92.0.1:4:92.0.1" "good-92.0.2:4:92.0.2" "good-92.0.3:4:92.0.3"
	"good-93.0.1:4:93.0.1" "good-93.0.2:4:93.0.2" "good-93.0.3:4:93.0.3"
)
fake_cc_of() { case "$1" in x86_64) echo "${CCT_TEST_CC_X86_64:-gcc}" ;; aarch64) echo "${CCT_TEST_CC_AARCH64:-aarch64-linux-gnu-gcc}" ;; esac; }
fakes_build() { # arch...
	local a cc dir spec name mode ver hash
	for a in "$@"; do
		cc=$(fake_cc_of "$a")
		if [ "$a" = x86_64 ] && [ "$(uname -m)" != x86_64 ] && [ -z "${CCT_TEST_CC_X86_64:-}" ]; then cc=x86_64-linux-gnu-gcc; fi
		if [ "$a" = aarch64 ] && [ "$(uname -m)" = aarch64 ] && [ -z "${CCT_TEST_CC_AARCH64:-}" ]; then cc=gcc; fi
		if ! command -v "$cc" >/dev/null 2>&1; then
			FAKES_NOTE[$a]="no C compiler '$cc' for $a on the host: the fake-binary sub-checks SKIP (set CCT_TEST_CC_$(tr '[:lower:]' '[:upper:]' <<<"$a"))"
			warn "${FAKES_NOTE[$a]}"
			continue
		fi
		hash=$({ cat "$TESTS_DIR/fixtures/fake.c"; "$cc" --version 2>/dev/null | head -n1; printf '%s\n' "${FAKE_SPECS[@]}"; } | sha256sum | cut -c1-12)
		dir=$CACHE_DIR/fakes/$hash/$a
		if [ ! -e "$dir/.done" ]; then
			mkdir -p "$dir"
			for spec in "${FAKE_SPECS[@]}"; do
				IFS=: read -r name mode ver <<<"$spec"
				"$cc" -O1 -o "$dir/$name" -DMODE="$mode" -DVER="\"$ver\"" "$TESTS_DIR/fixtures/fake.c" 2>>"$dir/build.log" ||
					{ FAKES_NOTE[$a]="building the fake binaries with $cc failed (see $dir/build.log): the fake-binary sub-checks SKIP"; warn "${FAKES_NOTE[$a]}"; break; }
			done
			[ -n "${FAKES_NOTE[$a]:-}" ] && continue
			: >"$dir/.done"
		fi
		FAKES_DIR_x[$a]=$dir
	done
}
declare -gA FAKES_DIR_x=() FAKES_NOTE=() FAKE_RELEASE_x=()
# A fake release in the mirror: the "good" fake of FAKE_RELEASE_VERSION as <v>/<platform>/claude with a manifest
# in the upstream shape (no claude.zst). A test can then run the whole installer - download, start-up check and the
# final `claude install` - against a binary that logs how it was started (CCT_FAKE_LOG, see fixtures/fake.c).
# Containers get CCT_FAKE_RELEASE (empty when the fakes could not be built for their architecture).
FAKE_RELEASE_VERSION=90.0.4
mirror_add_fake_release() { # arch...
	local a p v=$FAKE_RELEASE_VERSION f
	local -a plats=() done_archs=()
	for a in "$@"; do
		[ -n "${FAKES_DIR_x[$a]:-}" ] || continue
		f=${FAKES_DIR_x[$a]}/good-$v
		[ -x "$f" ] || continue
		p=$(platform_of "$a")
		mkdir -p "$MIRROR_DIR/$v/$p" && cp -f "$f" "$MIRROR_DIR/$v/$p/claude" || return 1
		plats+=("$p")
		done_archs+=("$a")
	done
	[ ${#plats[@]} -gt 0 ] || return 0
	python3 -I - "$v" "$MIRROR_DIR/$v" "${plats[@]}" <<'PYEOF' || return 1
import hashlib, json, os, sys
v, d, plats = sys.argv[1], sys.argv[2], sys.argv[3:]
m = {"version": v, "manifestSignatureEnforcement": "flag", "platforms": {}}
for p in plats:
    b = open(os.path.join(d, p, "claude"), "rb").read()
    m["platforms"][p] = {"binary": "claude", "checksum": hashlib.sha256(b).hexdigest(), "size": len(b)}
json.dump(m, open(os.path.join(d, "manifest.json"), "w"), indent=2)
PYEOF
	for a in "${done_archs[@]}"; do FAKE_RELEASE_x[$a]=$v; done
}
mirror_start() {
	[ -n "${MIRROR_PID:-}" ] && return 0
	mkdir -p "$RUN_OUT/mirror-server"
	python3 -I "$TESTS_DIR/lib/mirror_server.py" --root "$MIRROR_DIR" --outdir "$RUN_OUT/mirror-server" \
		>"$RUN_OUT/mirror-server/stdout.log" 2>&1 &
	MIRROR_PID=$!
	local i
	for i in $(seq 100); do [ -s "$RUN_OUT/mirror-server/port" ] && break; sleep 0.1; done
	[ -s "$RUN_OUT/mirror-server/port" ] || die "mirror server did not start (see $RUN_OUT/mirror-server)"
	MIRROR_PORT=$(cat "$RUN_OUT/mirror-server/port")
	MIRROR_URL=http://$GW:$MIRROR_PORT
	export MIRROR_PID MIRROR_PORT MIRROR_URL
	host_curl --max-time 5 "http://127.0.0.1:$MIRROR_PORT/latest" >/dev/null || die "mirror server not answering"
}
mirror_stop() { [ -n "${MIRROR_PID:-}" ] && { kill "$MIRROR_PID" 2>/dev/null; wait "$MIRROR_PID" 2>/dev/null; }; MIRROR_PID=; }

# ---- mock Anthropic API (per test) ----------------------------------------------------------------------------
# mock_start SCENARIO OUTDIR -> sets MOCK_PID MOCK_URL
mock_start() {
	local scen=$1 out=$2 i
	mkdir -p "$out"
	cp "$scen" "$out/scenario.json"
	python3 -I - "$scen" "$out" <<'EOF'
import json,sys,os
sc=json.load(open(sys.argv[1])); o=sys.argv[2]
def j(v): return "\n".join(v) if isinstance(v,list) else (v or "")
open(os.path.join(o,"setup.sh"),"w").write(j(sc.get("setup"))+"\n")
open(os.path.join(o,"post.sh"),"w").write(j(sc.get("post"))+"\n")
open(os.path.join(o,"prompt.txt"),"w").write(sc.get("prompt","e2e"))
EOF
	python3 -I "$TESTS_DIR/lib/mock_anthropic.py" --scenario "$out/scenario.json" --outdir "$out" --port 0 \
		>"$out/mock.stdout" 2>&1 &
	MOCK_PID=$!
	for i in $(seq 100); do [ -s "$out/port" ] && break; sleep 0.1; done
	[ -s "$out/port" ] || { warn "mock did not start"; cat "$out/mock.stdout" >&2; return 1; }
	MOCK_URL=http://$GW:$(cat "$out/port")
}
mock_stop() { [ -n "${MOCK_PID:-}" ] && { kill -TERM "$MOCK_PID" 2>/dev/null; wait "$MOCK_PID" 2>/dev/null; }; MOCK_PID=; }

# ---- containers -----------------------------------------------------------------------------------------------
# ctr_run [-n suffix] [-a arch] [-s seccomp.json] [-R] [-F] [-k] [-D] [-e K=V]... [-v host:ctr]... [-T path:size]...
#         IMAGE SCRIPT [ARGS...]
#   SCRIPT is a path relative to tests/container/ (runs as `bash /t/container/SCRIPT ARGS` as uid 1000).
#   -R  run as root (image env, no su; used for the root refusal test)
#   -F  no phone filesystem fixture (/bin -> /system/bin, fake getprop) even if CCT_TEST_PHONE_FS=1
#   -k  keep the container afterwards (for docker commit); otherwise it is removed unless --keep was given
#   -e  exported in the container (written to /out/env.sh; `docker run -e` does not survive the entrypoint's su)
#   -T  a tmpfs of that size at path (mode 1777), e.g. -T /small:200m for a low-storage HOME
#   -D  detached: start the container and return (LAST_CTR = its name; the caller removes it)
# Each container gets its own /out = $T_OUT/<suffix>. Exit status = the script's exit status.
ctr_run() {
	local suffix=c arch=$ARCH seccomp="" root=0 nophone=0 keep=0 detach=0 OPTIND=1 o
	local -a envs=() vols=()
	while getopts "n:a:s:RFkDe:v:T:" o; do
		case $o in
		n) suffix=$OPTARG ;; a) arch=$OPTARG ;; s) seccomp=$OPTARG ;; R) root=1 ;; F) nophone=1 ;; k) keep=1 ;;
		D) detach=1 ;;
		e) envs+=("$OPTARG") ;; v) vols+=(-v "$OPTARG") ;;
		T) vols+=(--tmpfs "${OPTARG%%:*}:rw,exec,size=${OPTARG#*:},mode=1777") ;; *) return 2 ;;
		esac
	done
	shift $((OPTIND - 1))
	local image=$1 script=$2
	shift 2
	local name out
	name=$(printf 'tests-%s-%s-%s' "$RUN_ID" "${CUR_TEST:-x}" "$suffix" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9_.\n-' '-')
	out=$T_OUT/$suffix
	mkdir -p "$out" && chmod 777 "$out"
	{
		printf 'export CCT_ARCH_T=%q CCT_PLATFORM_T=%q CCT_OLD=%q CCT_NEW=%q CCT_UPSTREAM_LATEST=%q CCT_UPSTREAM_STABLE=%q\n' \
			"$arch" "$(platform_of "$arch")" "$OLD" "$NEW" "${UPSTREAM_LATEST:-}" "${UPSTREAM_STABLE:-}"
		printf 'export CCT_MIRROR=%q CCT_GW=%q CCT_PHONE_ENV=%q CCT_CA=%q CCT_TEST_ID=%q\n' \
			"${MIRROR_URL:-}" "$GW" "$PHONE_ENV" "$([ -n "${CCT_TEST_CA_BUNDLE:-}" ] && echo 1 || echo 0)" "${CUR_TEST:-}"
		printf 'export CCT_FAKES=%q CCT_FAKES_NOTE=%q CCT_FAKE_RELEASE=%q\n' "$([ -n "${FAKES_DIR_x[$arch]:-}" ] && echo /fakes)" \
			"${FAKES_NOTE[$arch]:-fake binaries were not built for $arch}" "${FAKE_RELEASE_x[$arch]:-}"
		local kv
		for kv in "${envs[@]}"; do printf 'export %s=%q\n' "${kv%%=*}" "${kv#*=}"; done
	} >"$out/env.sh"
	local -a args=(run --name "$name" --platform "$(docker_platform_of "$arch")")
	if [ "$detach" = 1 ]; then args+=(-d); else args+=(-i); fi
	args+=(
		-v "$REPO_DIR:/repo:ro" -v "$TESTS_DIR:/t:ro" -v "$out:/out" "${vols[@]}")
	[ -n "${FAKES_DIR_x[$arch]:-}" ] && args+=(-v "${FAKES_DIR_x[$arch]}:/fakes:ro")
	if [ -n "${CCT_TEST_CA_BUNDLE:-}" ]; then
		args+=(-v "$CCT_TEST_CA_BUNDLE:$T_PREFIX/etc/tls/cert.pem:ro" -v "$CCT_TEST_CA_BUNDLE:/ca-bundle.crt:ro")
	fi
	[ -n "$seccomp" ] && args+=(--security-opt "seccomp=$seccomp")
	docker rm -f "$name" >/dev/null 2>&1
	if [ "$root" = 1 ]; then
		args+=(--user 0 --entrypoint /entrypoint_root.sh "$image" "$T_PREFIX/bin/bash" "/t/container/$script" "$@")
	elif [ "$PHONE_FS" = 1 ] && [ "$nophone" = 0 ]; then
		args+=(--user 0 --entrypoint /system/bin/sh "$image" /t/container/phone-root.sh "/t/container/$script" "$@")
	else
		args+=("$image" "$T_PREFIX/bin/bash" "/t/container/$script" "$@")
	fi
	say "[ctr $name] $image $script $*"
	local rc
	LAST_CTR=$name
	if [ "$detach" = 1 ]; then
		docker "${args[@]}" </dev/null >/dev/null
		return
	fi
	docker "${args[@]}" </dev/null
	rc=$?
	if [ "$keep" = 0 ] && [ "$KEEP" = 0 ]; then docker rm -f "$name" >/dev/null 2>&1; fi
	LAST_CTR=$name
	return $rc
}

# commit a stopped container as an image with the termux-docker entrypoint restored
ctr_commit() { # container image [label=value]...
	local c=$1 img=$2 l
	shift 2
	local -a ch=(--change 'ENTRYPOINT ["/entrypoint.sh"]' --change 'CMD ["login"]' --change 'USER 0')
	for l in "$@"; do ch+=(--change "LABEL $l"); done
	docker commit "${ch[@]}" "$c" "$img" >/dev/null
}

image_label() { docker image inspect -f "{{ index .Config.Labels \"$2\" }}" "$1" 2>/dev/null; }

# ---- snapshot images -------------------------------------------------------------------------------------------
# Base snapshot: pristine image + Termux second-stage bootstrap + glibc-repo/glibc/termux-exec-glibc + test tools
# (git, strace). Cached across runs (tag tests-cct-base:<arch>), rebuilt when its inputs change or --rebuild-base.
base_rev() { # arch
	{
		docker image inspect -f '{{.Id}}' "$(pristine_image "$1")" 2>/dev/null
		cat "$TESTS_DIR/container/base-setup.sh" "$TESTS_DIR/container/phone-root.sh"
		echo "phonefs=$PHONE_FS"
	} | sha256sum | cut -c1-16
}
ensure_pristine() { # arch
	docker image inspect "$(pristine_image "$1")" >/dev/null 2>&1 && return 0
	say "pulling $(pristine_image "$1")"
	docker pull --platform "$(docker_platform_of "$1")" "$(pristine_image "$1")" >/dev/null
}
ensure_base_image() { # arch -> sets BASE_IMAGE
	local arch=$1 rev img=tests-cct-base:$1 lock
	BASE_IMAGE=$img
	ensure_pristine "$arch" || { warn "cannot pull pristine image for $arch"; return 1; }
	rev=$(base_rev "$arch")
	if [ "${REBUILD_BASE:-0}" != 1 ] && [ "$(image_label "$img" cct.base.rev)" = "$rev" ]; then return 0; fi
	if [ -e "$RUN_OUT/.base-$arch.failed" ]; then warn "base image build already failed in this run"; return 1; fi
	lock=$CACHE_DIR/.base-$arch.lock
	mkdir -p "$CACHE_DIR"
	exec 9>"$lock"
	flock 9
	if [ "${REBUILD_BASE:-0}" != 1 ] && [ "$(image_label "$img" cct.base.rev)" = "$rev" ]; then exec 9>&-; return 0; fi
	say "building base snapshot $img (rev $rev) - one-time, several minutes (more under qemu)"
	local T_OUT=$RUN_OUT/_fixtures CUR_TEST=fixture
	if ctr_run -n "base-$arch" -a "$arch" -k "$(pristine_image "$arch")" base-setup.sh >"$RUN_OUT/base-$arch.log" 2>&1; then
		ctr_commit "$LAST_CTR" "$img" "cct.base.rev=$rev" "cct.tests=1"
		docker rm -f "$LAST_CTR" >/dev/null 2>&1
		REBUILD_BASE=0
		exec 9>&-
		say "base snapshot ready: $img"
		return 0
	fi
	docker rm -f "$LAST_CTR" >/dev/null 2>&1
	: >"$RUN_OUT/.base-$arch.failed"
	exec 9>&-
	warn "base snapshot build failed, see $RUN_OUT/base-$arch.log"
	tail -20 "$RUN_OUT/base-$arch.log" >&2
	return 1
}

# Installed snapshot: base + `install.sh $OLD` from the local mirror. One per run (the product changes between
# runs), removed at the end unless --keep. CCT_TEST_INSTALLED_IMAGE overrides it (e.g. a prototype image).
ensure_installed_image() { # arch -> sets INSTALLED_IMAGE
	local arch=$1 img=tests-cct-installed:$1-$RUN_ID
	if [ -n "${CCT_TEST_INSTALLED_IMAGE:-}" ]; then INSTALLED_IMAGE=$CCT_TEST_INSTALLED_IMAGE; return 0; fi
	INSTALLED_IMAGE=$img
	docker image inspect "$img" >/dev/null 2>&1 && return 0
	[ -e "$RUN_OUT/.installed-$arch.failed" ] && { warn "installed snapshot already failed in this run"; return 1; }
	require_product || return 1
	ensure_base_image "$arch" || return 1
	say "building installed snapshot $img (install.sh $OLD from the local mirror)"
	local T_OUT=$RUN_OUT/_fixtures CUR_TEST=fixture
	if ctr_run -n "installed-$arch" -a "$arch" -k "$BASE_IMAGE" install-snapshot.sh >"$RUN_OUT/installed-$arch.log" 2>&1; then
		ctr_commit "$LAST_CTR" "$img" "cct.tests=1" "cct.run=$RUN_ID"
		docker rm -f "$LAST_CTR" >/dev/null 2>&1
		echo "$img" >>"$RUN_OUT/.images"
		return 0
	fi
	docker rm -f "$LAST_CTR" >/dev/null 2>&1
	: >"$RUN_OUT/.installed-$arch.failed"
	warn "installed snapshot failed, see $RUN_OUT/installed-$arch.log"
	tail -30 "$RUN_OUT/installed-$arch.log" >&2
	return 1
}

require_product() {
	[ -f "$REPO_DIR/install.sh" ] && return 0
	warn "$REPO_DIR/install.sh not found (build it with tools/build.sh)"
	return 1
}

# ---- run-level setup / teardown --------------------------------------------------------------------------------
run_setup() {
	command -v docker >/dev/null || die "docker not found"
	command -v python3 >/dev/null || die "python3 not found (host side mock API / mirror)"
	docker info >/dev/null 2>&1 || die "docker daemon not reachable"
	if [ -n "${CCT_TEST_CA_BUNDLE:-}" ]; then
		[ -f "$CCT_TEST_CA_BUNDLE" ] || die "CCT_TEST_CA_BUNDLE=$CCT_TEST_CA_BUNDLE is not a file"
		CCT_TEST_CA_BUNDLE=$(readlink -f "$CCT_TEST_CA_BUNDLE")
	fi
	if [ -n "${CCT_TEST_CACHE:-}" ]; then
		[ -d "$CCT_TEST_CACHE" ] || die "CCT_TEST_CACHE=$CCT_TEST_CACHE is not a directory"
		CCT_TEST_CACHE=$(readlink -f "$CCT_TEST_CACHE")
	fi
	CACHE_DIR=${CCT_TEST_CACHE_DIR:-$TESTS_DIR/.cache}
	RUN_ID=$(date +%Y%m%d-%H%M%S)-$$
	RUN_OUT=$TESTS_DIR/.out/$RUN_ID
	# the mirror tree (symlinks to ~400 MB binaries) lives outside tests/.out, so log uploads never contain it
	MIRROR_DIR=$CACHE_DIR/mirror-$RUN_ID
	mkdir -p "$RUN_OUT" "$CACHE_DIR"
	ln -sfn "$RUN_ID" "$TESTS_DIR/.out/latest"
	GW=${CCT_TEST_GATEWAY:-$(docker network inspect bridge -f '{{(index .IPAM.Config 0).Gateway}}' 2>/dev/null)}
	[ -n "$GW" ] || die "cannot determine the docker bridge gateway (set CCT_TEST_GATEWAY)"
	export CCT_TEST_CA_BUNDLE CCT_TEST_CACHE CACHE_DIR RUN_ID RUN_OUT MIRROR_DIR GW
}

run_cleanup() {
	mirror_stop
	if [ -d "$MIRROR_DIR" ] && [ "$KEEP" != 1 ]; then rm -rf -- "$MIRROR_DIR"; fi
	if [ "$KEEP" = 1 ]; then
		say "kept containers/images (--keep): $(docker ps -a --filter "name=tests-$RUN_ID-" --format '{{.Names}}' | tr '\n' ' ')"
		[ -f "$RUN_OUT/.images" ] && say "kept images: $(tr '\n' ' ' <"$RUN_OUT/.images")"
		return 0
	fi
	local c
	for c in $(docker ps -a --filter "name=tests-$RUN_ID-" --format '{{.Names}}'); do docker rm -f "$c" >/dev/null 2>&1; done
	if [ -f "$RUN_OUT/.images" ]; then
		while read -r c; do docker rmi -f "$c" >/dev/null 2>&1; done <"$RUN_OUT/.images"
	fi
}
