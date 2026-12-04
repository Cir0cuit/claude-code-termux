#!/system/bin/sh
# Phone-filesystem fixture. Runs as root (docker --user 0 --entrypoint /system/bin/sh), then continues through the
# normal termux-docker entrypoint, which drops to uid 1000 with a clean environment.
#  - /bin -> /system/bin  (Android >= 9 layout; containers have no /bin, so /bin/sh would be ENOENT; C5 in docs/DESIGN.md)
#  - /system/bin/getprop  (fake; Termux's $PREFIX/bin/getprop wrapper execs it; the launcher reads the time zone,
#                          the installer the 64-bit ABI list for its 32-bit refusal)
# usage: phone-root.sh /t/container/SCRIPT [ARGS...]
[ -e /bin ] || ln -s /system/bin /bin
# always (re)written, so an image built with an older fixture cannot keep a stale getprop
if [ -d /system/bin ]; then
	case "$(uname -m)" in aarch64) abi=arm64-v8a abi32=armeabi-v7a ;; x86_64) abi=x86_64 abi32=x86 ;; *) abi=unknown abi32= ;; esac
	cat >/system/bin/getprop <<GETPROP
#!/system/bin/sh
# fake Android getprop (claude-code-termux tests)
case "\$1" in
# CCT_FAKE_TZ=GMT+03:00 simulates a device that reports a Java-style fixed offset (T19)
persist.sys.timezone) echo "\${CCT_FAKE_TZ-Europe/Berlin}" ;;
ro.build.version.sdk) echo 34 ;;
ro.build.version.release) echo 14 ;;
ro.product.cpu.abi) echo $abi ;;
ro.product.cpu.abilist) echo $abi${abi32:+,$abi32} ;;
# a 64-bit Android lists its 64-bit ABIs; CCT_FAKE_ABILIST64= (set, empty) simulates a 32-bit-only Android (T10)
ro.product.cpu.abilist64) echo "\${CCT_FAKE_ABILIST64-$abi}" ;;
ro.product.cpu.abilist32) echo $abi32 ;;
"") echo "[persist.sys.timezone]: [Europe/Berlin]"; echo "[ro.build.version.sdk]: [34]" ;;
*) echo ;;
esac
GETPROP
	chmod 755 /system/bin/getprop
fi
exec /entrypoint.sh "$PREFIX/bin/bash" "$@"
