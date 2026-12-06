#!/system/bin/sh
# Watches for installs/removals, gives the new package its data dirs, and makes
# the launcher re-query so the app actually shows up.
last=""
up=0
while true; do
    sleep 10
    case "$(getprop sys.boot_completed)" in 1) ;; *) continue ;; esac
    # 0.5.18 (owner, A36: Nothing OS sluggish, "on Nothing Phone 3a it's smooth"): 217 of 242 guest apps ran
    # uncompiled (dexopt status verify): a guest's apps are compiled by the background dexopt job, which waits for
    # an idle phone on its charger, rare in a session, and compiles only apps with a usage profile (22 of 242);
    # the images' own precompiled code does not hold with OneOS's patched framework. Owner: "It should compile apps
    # fully for all OS'es and all devices": once per framework (a set update changes it), two minutes after boot,
    # every app is compiled fully (speed), in the background so the network fix below keeps its pace.
    up=$((up + 1))
    # Selective hot-path ART compilation (ONEOS_GUEST_HOT_DEXOPT=1, default on; skipped when full
    # /data/oneos_dexopt.enable is active or already completed for this framework.jar): 90 s after boot,
    # compile only installed core UI/Media/AI packages at nice 19, once per framework.jar MD5.
    if [ $up -eq 9 ] && [ ! -f /data/oneos_dexopt.enable ] && [ ! -f /data/oneos_hot_dexopt.disable ]; then
        key=$(cat /system/framework/framework.jar 2>/dev/null | md5sum | cut -d' ' -f1)
        if [ -n "$key" ] && [ "$(cat /data/oneos_hot_dexopt.done 2>/dev/null)" != "$key" ] && [ "$(cat /data/oneos_dexopt.done 2>/dev/null)" != "$key" ]; then
            ( HOT_PKGS="com.android.systemui com.oplus.launcher com.sec.android.app.launcher com.coloros.gallery3d com.sec.android.app.camera com.android.settings com.oplus.aiunit com.oplus.battery"
              : > /data/oneos_hot_dexopt.log
              compiled=0
              for p in $HOT_PKGS; do
                  pm path "$p" >/dev/null 2>&1 || continue
                  nice -n 19 cmd package compile -m speed "$p" >> /data/oneos_hot_dexopt.log 2>&1 && compiled=$((compiled + 1))
              done
              [ "$compiled" -gt 0 ] && echo "$key" > /data/oneos_hot_dexopt.done
              echo "$(date) hot_dexopt: compiled $compiled core package(s) for framework $key" >> /data/app_storage.log ) < /dev/null > /dev/null 2>&1 &
        fi
    fi
    # 0.5.22 (owner, 11-18: "I dont need OneOS optimization step"; it slowed the phone down with no gain
    # he could see): off by default for every system. A guest file /data/oneos_dexopt.enable (the stage's
    # data/oneos_dexopt.enable) turns it back on.
    if [ $up -eq 12 ] && [ -f /data/oneos_dexopt.enable ]; then
        # Keyed on the boot class path's framework.jar only: the apps' compiled code depends on it, never on
        # services.jar (0.5.20: a services-only set update, the ColorOS fingerprint fix, started all 486 again).
        # An app whose code is still up to date is skipped by compile itself.
        key=$(cat /system/framework/framework.jar 2>/dev/null | md5sum | cut -d' ' -f1)
        # The 0.5.18-0.5.19 key (framework.jar and services.jar together) of a finished run counts as this one.
        okey=$(cat /system/framework/framework.jar /system/framework/services.jar 2>/dev/null | md5sum | cut -d' ' -f1)
        [ -n "$key" ] && [ "$(cat /data/oneos_dexopt.done 2>/dev/null)" = "$okey" ] && echo "$key" > /data/oneos_dexopt.done
        if [ -n "$key" ] && [ "$(cat /data/oneos_dexopt.done 2>/dev/null)" != "$key" ]; then
            # App by app, with its progress in a notification (owner: show that it is optimizing); the last one
            # says it is done and is swiped away (a shell notification cannot be withdrawn).
            # As the shell user: a notification root posts names the package "root" and the notification
            # service drops it ("Cannot fix notification ... NameNotFoundException: root"; A36 ColorOS and
            # Nothing OS, 0.5.19: the progress never showed).
            ( note() { if [ -x /data/oneos_bin/busybox ]; then /data/oneos_bin/busybox setuidgid 2000 cmd notification post -S bigtext -t "$1" oneos_dexopt "$2"; else cmd notification post -S bigtext -t "$1" oneos_dexopt "$2"; fi > /dev/null 2>&1; }
              pkgs=$(pm list packages 2>/dev/null | sed -n 's/^package://p')
              total=$(printf '%s\n' "$pkgs" | grep -c .)
              echo "$(date) dexopt: compiling all $total apps fully for this framework" >> /data/app_storage.log
              note "Optimizing apps for this system" "0 / $total · the phone may be warm and slower until it is done"
              i=0; : > /data/oneos_dexopt.log
              for p in $pkgs; do
                  i=$((i + 1))
                  cmd package compile -m speed "$p" >> /data/oneos_dexopt.log 2>&1
                  [ $((i % 5)) -eq 0 ] && note "Optimizing apps for this system" "$i / $total · the phone may be warm and slower until it is done"
              done
              echo "$key" > /data/oneos_dexopt.done
              note "Apps optimized ✓" "All $total apps are compiled for this system."
              echo "$(date) dexopt: done" >> /data/app_storage.log ) < /dev/null > /dev/null 2>&1 &
        fi
    fi
    netout=$(/system/bin/sh /data/local/tmp/net_fix.sh 2>/dev/null)
    [ -n "$netout" ] && echo "$(date) $netout" >> /data/app_storage.log
    cur=$(md5sum /data/system/packages.list 2>/dev/null | cut -d' ' -f1)
    # 0.5.18: the sweep (a few processes per package) only when the package list changed, and every 5 minutes;
    # every 10 s it was about 6 % of a core all session (owner, A36: Nothing OS sluggish).
    # 0.5.56: every 30 minutes besides a change (owner, A36 Evolution X "laggy sometimes": a sweep forks about
    # 1,200 stat calls for 240 apps; the reinstall it repairs always changes the package list).
    sweeps=$(( ${sweeps:-0} + 1 )); out=''
    if [ "$cur" != "$last" ] || [ $sweeps -ge 180 ]; then
        sweeps=0
        out=$(/system/bin/sh /data/local/tmp/ensure_app_storage.sh 2>/dev/null)
    fi
    if [ -n "$last" ] && { [ "$cur" != "$last" ] || [ -n "$out" ]; }; then
        # A package appeared or went away. LauncherApps caches the app list, so
        # something installed from Aurora or Play Store is missing from both the
        # drawer and app search until the launcher re-queries. Restarting the
        # launcher forces that and does not touch whatever app is in front.
        am force-stop com.android.launcher3 2>/dev/null
        echo "$(date) package list changed -> launcher refreshed ${out:+($out)}" >> /data/app_storage.log
    elif [ -n "$out" ]; then
        echo "$(date) $out" >> /data/app_storage.log
    fi
    last=$cur
done
