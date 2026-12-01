#!/system/bin/sh
# Phone-filesystem fixture. Runs as root (docker --user 0 --entrypoint /system/bin/sh), then continues through the
# normal termux-docker entrypoint, which drops to uid 1000 with a clean environment.
#  - /bin -> /system/bin  (Android >= 9 layout; containers have no /bin, so /bin/sh would be ENOENT; SYNTHESIS C5)
#  - /system/bin/getprop  (fake; Termux's $PREFIX/bin/getprop wrapper execs it; the launcher reads the time zone)
# usage: phone-root.sh /t/container/SCRIPT [ARGS...]
[ -e /bin ] || ln -s /system/bin /bin
if [ ! -e /system/bin/getprop ]; then
	case "$(uname -m)" in aarch64) abi=arm64-v8a ;; x86_64) abi=x86_64 ;; *) abi=unknown ;; esac
	cat >/system/bin/getprop <<GETPROP
#!/system/bin/sh
# fake Android getprop (claude-code-termux tests)
case "\$1" in
persist.sys.timezone) echo Europe/Berlin ;;
ro.build.version.sdk) echo 34 ;;
ro.build.version.release) echo 14 ;;
ro.product.cpu.abi | ro.product.cpu.abilist) echo $abi ;;
"") echo "[persist.sys.timezone]: [Europe/Berlin]"; echo "[ro.build.version.sdk]: [34]" ;;
*) echo ;;
esac
GETPROP
	chmod 755 /system/bin/getprop
fi
exec /entrypoint.sh "$PREFIX/bin/bash" "$@"
