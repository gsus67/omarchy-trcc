#!/usr/bin/env bash
set -euo pipefail
purge=false
if [[ ${1:-} == --purge ]]; then purge=true
elif [[ $# -gt 0 ]]; then echo "Uso: bash uninstall.sh [--purge]" >&2; exit 2; fi
config_root="${XDG_CONFIG_HOME:-$HOME/.config}"
state_root="${XDG_STATE_HOME:-$HOME/.local/state}"
runtime="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
# Stop the resume watcher first so it cannot restart the engine.
systemctl --user disable --now omarchy-trcc-resume.service 2>/dev/null || true
systemctl --user disable --now omarchy-trcc.service 2>/dev/null || true
# The plugin id was omarchy-trcc before v0.0.6.
for id in io.github.gsus67.omarchy-trcc omarchy-trcc; do
  omarchy plugin disable "$id" 2>/dev/null || true
  if [[ -d "$config_root/omarchy/plugins/$id" ]]; then
    omarchy plugin remove "$id" --yes
  fi
done
rm -f "$config_root/systemd/user/omarchy-trcc.service" "$config_root/systemd/user/omarchy-trcc-resume.service"
systemctl --user daemon-reload
rm -f "$runtime/omarchy-trcc.sock" "$runtime/omarchy-trcc.sock.lock"
rm -f "$state_root/omarchy-trcc/bin/trofeo-engine" "$state_root/omarchy-trcc/bin/omarchy-trcc-resume-watch.sh" "$state_root/omarchy-trcc/.engine-version" "$state_root/omarchy-trcc/.bootstrap.lock" \
  "$state_root/omarchy-trcc/.restart-driver.lock"
# Limpieza de instalaciones antiguas (ya no se crean).
rm -f "$state_root/omarchy-trcc/usb-port" "$state_root/omarchy-trcc/usb-port.tmp"
rmdir "$state_root/omarchy-trcc/bin" 2>/dev/null || true
if $purge; then
  rm -rf -- "$state_root/omarchy-trcc"
  if [[ -f /etc/udev/rules.d/70-omarchy-trcc.rules ]]; then
    sudo rm -f /etc/udev/rules.d/70-omarchy-trcc.rules
    sudo udevadm control --reload-rules
  fi
  if [[ -f /etc/systemd/system/omarchy-trcc-power.service || -f /usr/local/libexec/omarchy-trcc-power ]]; then
    sudo systemctl disable --now omarchy-trcc-power.service 2>/dev/null || true
    sudo rm -f /etc/systemd/system/omarchy-trcc-power.service /usr/local/libexec/omarchy-trcc-power
    sudo rmdir /usr/local/libexec 2>/dev/null || true
    sudo systemctl daemon-reload
  fi
fi
echo 'Omarchy TRCC desinstalado.'
