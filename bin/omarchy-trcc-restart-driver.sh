#!/usr/bin/env bash
# Reinicia el motor de Omarchy TRCC e intenta recuperar la pantalla USB.
#
# Uso: omarchy-trcc-restart-driver.sh [VID:PID]   (por defecto 0416:5302)
#
# - Si el dispositivo aparece en el bus USB (sysfs), lo resetea con usbreset (si existe).
# - Si no aparece, nunca toca el controlador xHCI completo (teclado y ratón
#   comparten bus): solo desactiva y reactiva su puerto concreto cuando se
#   conoce y está libre, pidiendo permiso con pkexec. Si no se puede, pide
#   reconectar el cable.
# - Reinicia omarchy-trcc.service y comprueba el resultado.
#
# Escribe una línea JSON {"ok":bool,"message":str} en stdout para el panel y
# avisa con notify-send. Ejecutarlo varias veces es seguro: un candado evita
# ejecuciones simultáneas.
set -euo pipefail

readonly target_unit="omarchy-trcc.service"
readonly usb_id="${1:-0416:5302}"
readonly state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy-trcc"
readonly port_file="$state_dir/usb-port"
readonly lock_file="$state_dir/.restart-driver.lock"
readonly reappear_timeout=20
readonly service_timeout=10
readonly disconnect_delay=2
readonly settle_delay=1

language="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
language="${language%%[_.-]*}"
language="${language,,}"

# msg ES EN: elige el texto según el idioma del entorno.
msg() {
    if [[ "$language" == "es" ]]; then printf '%s' "$1"; else printf '%s' "$2"; fi
}

json_escape() {
    local text="$1"
    text="${text//\\/\\\\}"
    text="${text//\"/\\\"}"
    text="${text//$'\n'/ }"
    # Sin caracteres de control: el JSON queda válido y en una sola línea.
    printf '%s' "$text" | tr -d '[:cntrl:]'
}

# finish OK MENSAJE: notifica, imprime el JSON y termina.
finish() {
    local ok="$1" message="$2" urgency="normal"
    [[ "$ok" == "true" ]] || urgency="critical"
    if command -v notify-send >/dev/null 2>&1; then
        notify-send --app-name="Omarchy TRCC" --urgency="$urgency" \
            "Omarchy TRCC" "$message" </dev/null >/dev/null 2>&1 || true
    fi
    printf '{"ok":%s,"message":"%s"}\n' "$ok" "$(json_escape "$message")"
    exit 0
}

log() { printf '%s\n' "$*" >&2; }

if [[ ! "$usb_id" =~ ^[0-9a-fA-F]{4}:[0-9a-fA-F]{4}$ ]]; then
    finish false "$(msg "Identificador USB no válido (se espera VVVV:PPPP)" "Invalid USB id (expected VVVV:PPPP)")"
fi
readonly vendor="${usb_id%%:*}" product="${usb_id##*:}"

if ! mkdir -p "$state_dir"; then
    finish false "$(msg "No se pudo crear el directorio de estado $state_dir" \
        "Could not create the state directory $state_dir")"
fi
# Sin set -e de por medio: si no se puede abrir el candado, se informa en JSON.
if ! exec 9>"$lock_file"; then
    finish false "$(msg "No se pudo abrir el candado $lock_file" "Could not open the lock file $lock_file")"
fi
if ! flock -n 9; then
    finish false "$(msg "Ya hay un reinicio del driver en curso" "A driver restart is already running")"
fi

# Nombre sysfs (p. ej. 1-4 o 1-2.3) del dispositivo conectado, si está.
sysfs_name() {
    local dir
    for dir in /sys/bus/usb/devices/*; do
        [[ -r "$dir/idVendor" && -r "$dir/idProduct" ]] || continue
        if [[ "$(<"$dir/idVendor")" == "${vendor,,}" && "$(<"$dir/idProduct")" == "${product,,}" ]]; then
            printf '%s' "${dir##*/}"
            return 0
        fi
    done
    return 1
}

usb_present() { sysfs_name >/dev/null; }

valid_name() { [[ "$1" =~ ^[0-9]+-[0-9]+(\.[0-9]+)*$ ]]; }

# Recuerda el puerto mientras el dispositivo está conectado, para poder
# recuperarlo después si desaparece del bus.
remember_port() {
    local name
    name="$(sysfs_name)" || return 0
    valid_name "$name" || return 0
    { printf '%s\n' "$name" >"$port_file.tmp" && mv -f "$port_file.tmp" "$port_file"; } ||
        log "No se pudo guardar el puerto en $port_file"
}

# Último nombre sysfs conocido: el guardado o, si no, el del log del kernel.
last_known_name() {
    local name=""
    if [[ -r "$port_file" ]]; then
        name="$(head -n1 "$port_file")"
    fi
    if ! valid_name "$name"; then
        name="$(journalctl -k -b --no-pager -o cat \
            -g "idVendor=${vendor,,}, idProduct=${product,,}" 2>/dev/null </dev/null |
            sed -nE 's/^usb ([0-9]+-[0-9.]+): New USB device found.*/\1/p' | tail -n1)" || name=""
    fi
    valid_name "$name" || return 1
    printf '%s' "$name"
}

# Directorio sysfs del puerto del hub donde cuelga NOMBRE.
port_dir() {
    local name="$1" bus parent number
    if [[ "$name" == *.* ]]; then
        parent="${name%.*}"
        number="${name##*.}"
        printf '/sys/bus/usb/devices/%s:1.0/%s-port%s' "$parent" "$parent" "$number"
    else
        bus="${name%%-*}"
        number="${name#*-}"
        printf '/sys/bus/usb/devices/%s-0:1.0/usb%s-port%s' "$bus" "$bus" "$number"
    fi
}

wait_for_device() {
    local waited=0
    until usb_present; do
        ((waited >= reappear_timeout)) && return 1
        sleep 1
        waited=$((waited + 1))
    done
    sleep "$settle_delay"
}

# Desactiva y reactiva solo el puerto del dispositivo. Devuelve 1 si no se
# puede hacer de forma segura.
cycle_port() {
    local name port
    name="$(last_known_name)" || { log "Puerto de $usb_id desconocido"; return 1; }
    port="$(port_dir "$name")"
    if [[ ! -e "$port/disable" ]]; then
        log "El puerto $port no admite desactivación"
        return 1
    fi
    # Si hay otro dispositivo enumerado en ese puerto, no se toca.
    if [[ -e "/sys/bus/usb/devices/$name" ]]; then
        log "El puerto $name está ocupado por otro dispositivo; no se toca"
        return 1
    fi
    command -v pkexec >/dev/null 2>&1 || { log "pkexec no disponible"; return 1; }
    log "Reactivando el puerto $name ($port)"
    # Ruta como argumento posicional: nada se interpola dentro del script.
    # El trap EXIT reactiva SIEMPRE el puerto (printf 0, hasta 3 intentos con
    # 1 s entre ellos), también ante una señal. Sale con el código de la
    # escritura de disable=1; si esa escritura fue bien pero los 3 intentos de
    # reactivación fallan, o llega una señal, sale con error.
    # shellcheck disable=SC2016
    timeout 120 pkexec --disable-internal-agent /bin/sh -c '
        port=$1 rc=1
        restore() {
            trap - EXIT; trap "" HUP INT TERM
            tries=0
            until printf 0 > "$port"; do
                tries=$((tries + 1))
                if [ "$tries" -ge 3 ]; then
                    [ "$rc" -ne 0 ] || rc=1
                    break
                fi
                sleep 1
            done
            exit "$rc"
        }
        trap restore EXIT
        trap "rc=129; exit" HUP
        trap "rc=130; exit" INT
        trap "rc=143; exit" TERM
        printf 1 > "$port"
        rc=$?
        [ "$rc" -ne 0 ] || sleep "$2"
    ' sh "$port/disable" "$disconnect_delay" \
        </dev/null >&2 || { log "No se pudo reactivar el puerto $name"; return 1; }
}

usb_ok=false
if usb_present; then
    remember_port
    if command -v usbreset >/dev/null 2>&1; then
        log "Reseteando $usb_id con usbreset"
        usbreset "$usb_id" </dev/null >&2 || log "Fallo en usbreset $usb_id; se continúa"
        sleep "$disconnect_delay"
    else
        log "usbreset no está instalado; solo se reinicia el servicio"
    fi
    wait_for_device && usb_ok=true
else
    log "$usb_id no aparece en el bus USB"
    if cycle_port && wait_for_device; then
        usb_ok=true
        remember_port
    fi
fi

if ! systemctl --user restart "$target_unit" </dev/null >&2; then
    finish false "$(msg "No se pudo reiniciar $target_unit. Revisa: journalctl --user -u $target_unit" \
        "Could not restart $target_unit. Check: journalctl --user -u $target_unit")"
fi

waited=0
until systemctl --user is-active --quiet "$target_unit" </dev/null; do
    if ((waited >= service_timeout)); then
        finish false "$(msg "$target_unit no quedó activo tras reiniciarlo" "$target_unit is not active after the restart")"
    fi
    sleep 1
    waited=$((waited + 1))
done

if [[ "$usb_ok" == "true" ]]; then
    finish true "$(msg "Driver reiniciado y pantalla USB $usb_id detectada" "Driver restarted and USB display $usb_id detected")"
fi
finish false "$(msg "Driver reiniciado, pero la pantalla USB $usb_id no aparece. Desconecta y vuelve a conectar su cable USB." \
    "Driver restarted, but USB display $usb_id is missing. Unplug its USB cable and plug it back in.")"
