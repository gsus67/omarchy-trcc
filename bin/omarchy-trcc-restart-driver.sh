#!/usr/bin/env bash
# Reinicia el motor de Omarchy TRCC e intenta recuperar la pantalla USB, sin root.
#
# Uso: omarchy-trcc-restart-driver.sh [VID:PID]   (por defecto 0416:5302)
#
# - Si el dispositivo aparece en el bus USB (sysfs), lo resetea con usbreset
#   (si está instalado; el acceso lo da la regla udev de setup.sh).
# - Si no aparece, no se puede recuperar por software sin root: pide
#   desconectar y volver a conectar el cable o cambiar de puerto.
# - En ambos casos reinicia omarchy-trcc.service y comprueba el resultado.
#
# Escribe una línea JSON {"ok":bool,"message":str} en stdout para el panel y
# avisa con notify-send. Ejecutarlo varias veces es seguro: un candado evita
# ejecuciones simultáneas.
set -euo pipefail

readonly target_unit="omarchy-trcc.service"
readonly usb_id="${1:-0416:5302}"
readonly state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy-trcc"
readonly lock_file="$state_dir/.restart-driver.lock"
readonly reappear_timeout=20
readonly service_timeout=10
readonly reset_delay=2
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
    local ok="$1" message="$2" urgency="normal" expire=4000
    [[ "$ok" == "true" ]] || { urgency="critical"; expire=8000; }
    if command -v notify-send >/dev/null 2>&1; then
        notify-send --app-name="Omarchy TRCC" --urgency="$urgency" \
            --expire-time="$expire" \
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

# El dispositivo está en el bus USB si sysfs lo enumera.
usb_present() {
    local dir
    for dir in /sys/bus/usb/devices/*; do
        [[ -r "$dir/idVendor" && -r "$dir/idProduct" ]] || continue
        if [[ "$(<"$dir/idVendor")" == "${vendor,,}" && "$(<"$dir/idProduct")" == "${product,,}" ]]; then
            return 0
        fi
    done
    return 1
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

usb_ok=false
if usb_present; then
    if command -v usbreset >/dev/null 2>&1; then
        log "Reseteando $usb_id con usbreset"
        usbreset "$usb_id" </dev/null >&2 || log "Fallo en usbreset $usb_id; se continúa"
        sleep "$reset_delay"
    else
        log "usbreset no está instalado; solo se reinicia el servicio"
    fi
    wait_for_device && usb_ok=true
else
    log "$usb_id no aparece en el bus USB"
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
finish false "$(msg "Driver reiniciado, pero la pantalla $usb_id no aparece en USB. Desconecta y vuelve a conectar su cable USB o cámbialo a otro puerto." \
    "Driver restarted, but display $usb_id does not show up on USB. Unplug its USB cable and plug it back in, or move it to another port.")"
