
# CRUX-ARM Minimal - DroidSpaces
# Architecture: aarch64
# Libc: glibc
# Init: SysVinit (CRUX BSD-style init scripts)

# --------------------------------------------------
# Bootstrap official CRUX-ARM rootfs
# --------------------------------------------------
FROM alpine:3.23 AS bootstrap

RUN apk add --no-cache curl tar xz

WORKDIR /rootfs

RUN curl -fL \
    https://git.crux.nu/system/crux-rootfs/releases/download/3.8/crux-3.8-arm64.rootfs.tar.xz \
    -o /tmp/crux-rootfs.tar.xz && \
    tar -xJf /tmp/crux-rootfs.tar.xz -C /rootfs && \
    rm -f /tmp/crux-rootfs.tar.xz


# --------------------------------------------------
# Base rootfs
# --------------------------------------------------
FROM scratch AS base

COPY --from=bootstrap /rootfs /


# --------------------------------------------------
# Customize CRUX-ARM
# --------------------------------------------------
FROM base AS customizer

RUN set -eux; \
    test -x /bin/sh; \
    test -x /sbin/init; \
    mkdir -p /run/sshd /run/droidspaces \
             /usr/lib/droidspaces; \
    echo "crux-droidspaces" > /etc/hostname; \
    if grep -q '^HOSTNAME=' /etc/rc.conf; then \
        sed -i 's/^HOSTNAME=.*/HOSTNAME=crux-droidspaces/' /etc/rc.conf; \
    else \
        echo 'HOSTNAME=crux-droidspaces' >> /etc/rc.conf; \
    fi

# --------------------------------------------------
# Android networking groups
# --------------------------------------------------
RUN set -eux; \
    for entry in "aid_inet:3003" "aid_net_raw:3004" "aid_net_admin:3005"; do \
        group="${entry%%:*}"; \
        gid="${entry##*:}"; \
        if ! grep -q "^${group}:" /etc/group; then \
            printf '%s:x:%s:root\n' "$group" "$gid" >> /etc/group; \
        else \
            sed -i "/^${group}:/ s/$/,root/" /etc/group; \
        fi; \
    done; \
    for group in input video tty; do \
        if grep -q "^${group}:" /etc/group; then \
            sed -i "/^${group}:/ s/$/,root/" /etc/group; \
        fi; \
    done

# --------------------------------------------------
# DroidSpaces network service
# --------------------------------------------------

RUN cat > /etc/rc.d/droidspaces <<'SCRIPT'
#!/bin/sh

PATH=/sbin:/bin:/usr/sbin:/usr/bin

CONFIG=/run/droidspaces/container.config
STATE=/run/droidspaces/network-mode
DHCP_MARKER=/run/droidspaces/dhcpcd-managed

log() {
    echo "[droidspaces] $*"
}

get_mode() {
    if [ ! -r "$CONFIG" ]; then
        log "Container configuration unavailable."
        echo unknown
        return
    fi

    mode=$(sed -n 's/^net_mode=//p' "$CONFIG" | sed -n '1p' | tr -d '\r')

    case "$mode" in
        nat|host|none|gateway|macvlan)
            echo "$mode"
            ;;
        *)
            log "Unknown network mode: $mode"
            echo unknown
            ;;
    esac
}

start_service() {
    mode=$(get_mode)

    log "Network mode: $mode"

    case "$mode" in
        nat)
            log "NAT: using DroidSpaces built-in DHCP."
            log "No DHCP client required."
            ;;

        host)
            log "HOST: using Android network stack."
            log "Network configuration untouched."
            ;;

        none)
            log "NONE: isolated network."
            log "Only loopback is available."
            ;;

        gateway|macvlan)
            log "$mode: starting DHCP client."

            if [ ! -x /etc/rc.d/dhcpcd ]; then
                log "ERROR: CRUX dhcpcd service unavailable."
                return 1
            fi

            if /etc/rc.d/dhcpcd start; then
                touch "$DHCP_MARKER"
            else
                log "ERROR: dhcpcd failed."
                return 1
            fi
            ;;

        unknown)
            log "Unknown mode. Skipping network configuration."
            return 1
            ;;
    esac

    echo "$mode" > "$STATE"
    log "Network initialization completed."
}

stop_service() {
    log "Stopping DroidSpaces networking."

    if [ -f "$DHCP_MARKER" ]; then
        /etc/rc.d/dhcpcd stop || true
        rm -f "$DHCP_MARKER"
    fi

    rm -f "$STATE"
}

status_service() {
    if [ -f "$STATE" ]; then
        log "Active mode: $(cat "$STATE")"
    else
        log "Detected mode: $(get_mode)"
        log "Service not initialized."
    fi

    if command -v ip >/dev/null 2>&1; then
        ip addr show
    fi
}

case "${1:-}" in
    start)
        start_service
        ;;
    stop)
        stop_service
        ;;
    restart)
        stop_service
        start_service
        ;;
    status)
        status_service
        ;;
    *)
        echo "Usage: $0 {start|stop|restart|status}"
        exit 1
        ;;
esac
SCRIPT

RUN chmod 755 /etc/rc.d/droidspaces

# --------------------------------------------------
# Configure native CRUX services
# --------------------------------------------------

# Keep existing services, but remove network services
# that conflict with DroidSpaces networking.
RUN set -eux; \
    awk '\
    /^[[:space:]]*SERVICES[[:space:]]*=/ { \
        line=$0; \
        sub(/^[^=]*=/, "", line); \
        gsub(/[()]/, " ", line); \
        n=split(line, a, /[[:space:]]+/); \
        out=""; \
        haslo=0; \
        for (i=1; i<=n; i++) { \
            if (a[i]=="" || a[i]=="net" || a[i]=="dhcpcd" || a[i]=="droidspaces") \
                continue; \
            if (a[i]=="lo") haslo=1; \
            out=out " " a[i]; \
        } \
        if (!haslo) out=" lo" out; \
        print "SERVICES=(" substr(out, 2) " droidspaces)"; \
        found=1; \
        next; \
    } \
    { print } \
    END { \
        if (!found) print "SERVICES=(lo droidspaces crond)"; \
    }' /etc/rc.conf > /tmp/rc.conf; \
    cat /tmp/rc.conf > /etc/rc.conf; \
    rm -f /tmp/rc.conf; \
    chmod 644 /etc/rc.conf

# --------------------------------------------------
# Container configuration
# --------------------------------------------------

RUN set -eux; \
    mkdir -p /run/droidspaces /var/log; \
    test -x /sbin/init; \
    test -x /etc/rc.d/droidspaces; \
    test -f /etc/rc.local; \
    test -f /etc/rc.shutdown; \
    grep '^SERVICES=' /etc/rc.conf

# --------------------------------------------------
# Export rootfs for DroidSpaces
# --------------------------------------------------
FROM scratch AS export

LABEL droidspaces.name="CRUX-ARM Minimal" \
      droidspaces.distro="CRUX-ARM" \
      droidspaces.description="Minimal CRUX ARM64 with glibc and native SysVinit. DroidSpaces-aware networking. CLI only." \
      droidspaces.author="Acrym48"

COPY --from=customizer / /
