#!/data/data/com.termux/files/usr/bin/bash
# Builds the base snapshot: pristine Termux + second-stage bootstrap + the runtime packages the installer would
# install (glibc-repo, glibc, termux-exec-glibc) + test tools (git for the git-hook test, strace for T11).
# The installer skips already-installed packages, so tests on this snapshot do not touch apt.
. /t/container/lib.sh
section "base snapshot ($CCT_ARCH_T)"
bootstrap_second_stage
export DEBIAN_FRONTEND=noninteractive
APT=(apt-get -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold -o DPkg::Lock::Timeout=300)
step() { local d=$1; shift; if "$@" </dev/null >>"$OUTD/apt.log" 2>&1; then ok "$d"; else bad "$d (see apt.log)"; tail -20 "$OUTD/apt.log"; finish; fi; }
step "apt-get update" "${APT[@]}" update
# what `pkg upgrade` runs: the image is older than the repository, and Termux packages carry no versioned dependencies - a
# new git next to an old openssl does not even link
step "apt-get full-upgrade" "${APT[@]}" full-upgrade
step "install glibc-repo" "${APT[@]}" install glibc-repo
step "apt-get update (glibc repo)" "${APT[@]}" update
step "install glibc termux-exec-glibc git strace" "${APT[@]}" install --no-install-recommends glibc termux-exec-glibc git strace
apt-get clean >/dev/null 2>&1
dpkg -l | awk '/^ii/ && /glibc|termux-exec|git |strace/{print "  .... " $2, $3}'
finish
