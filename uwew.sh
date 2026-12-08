#!/bin/sh
# =============================================================================
# Alpine Linux: Sway + waybar (трей, taskbar, питание, хоткеи) + Bluetooth +
# PipeWire + Flatpak + doas + user "user". Только OpenRC, без systemd/elogind.
# Запускать от root на свежей установке:  # sh setup-sway.sh
# =============================================================================
set -eu

USER_NAME="user"
USER_PASSWORD="${USER_PASSWORD:-}"   # или скрипт спросит пароль интерактивно

[ "$(id -u)" -eq 0 ] || { echo "ОШИБКА: запускай от root"; exit 1; }

echo "==> 1. Репозиторий community"
if ! grep -q '/community' /etc/apk/repositories; then
    sed -i -e 's|^\(https\?://[^ ]*/alpine/[^/]*\)/main$|\1/main\n\1/community|' \
        /etc/apk/repositories
    grep -q '/community' /etc/apk/repositories || \
        echo "https://dl-cdn.alpinelinux.org/alpine/latest-stable/community" \
        >> /etc/apk/repositories
fi
apk update

echo "==> 2. Пакеты"
apk add \
    sway xwayland foot wmenu swaylock swaylockd swaybg swayidle grim wl-clipboard \
    font-dejavu \
    waybar \
    seatd dbus dbus-x11 polkit \
    eudev udev-init-scripts \
    bluez bluez-openrc blueman \
    pipewire pipewire-pulse pipewire-alsa pipewire-spa-bluez wireplumber \
    flatpak doas mkrundir powerctl \
    xdg-desktop-portal xdg-desktop-portal-wlr xdg-desktop-portal-gtk \
    xdg-user-dirs
# прошивки для BT-адаптеров, если понадобится:  apk add linux-firmware

echo "==> 3. Пользователь '$USER_NAME'"
if ! id "$USER_NAME" >/dev/null 2>&1; then
    adduser -D -s /bin/ash "$USER_NAME"
fi
if [ -n "$USER_PASSWORD" ]; then
    echo "$USER_NAME:$USER_PASSWORD" | chpasswd
else
    passwd "$USER_NAME"
fi

echo "==> 4. Группы"
for g in wheel seat video audio input netdev lp disk storage bluetooth pipewire; do
    addgroup "$USER_NAME" "$g" 2>/dev/null || true
done

echo "==> 5. doas (nopass на любые команды root: powerctl, poweroff, reboot...)"
cat > /etc/doas.conf <<EOF
permit nopass $USER_NAME as root
EOF
chown root:root /etc/doas.conf
chmod 0600 /etc/doas.conf

echo "==> 6. Модули ядра btusb/uhid"
echo "btusb" > /etc/modules-load.d/btusb.conf
echo "uhid"  > /etc/modules-load.d/uhid.conf

echo "==> 7. System-сервисы OpenRC"
rc-update add udev sysinit
rc-update add udev-trigger sysinit
rc-update add udev-settle sysinit
rc-update add udev-postmount default
rc-update add dbus default
rc-update add polkit default
rc-update add seatd default
rc-update add bluetooth default
rc-service udev start
rc-service udev-trigger start
rc-service udev-settle start
rc-service udev-postmount start
rc-service dbus start
rc-service polkit start
rc-service seatd start
rc-service bluetooth start

UHOME="/home/$USER_NAME"

echo "==> 8. Конфиг sway"
mkdir -p "$UHOME/.config/sway"
cp /etc/sway/config "$UHOME/.config/sway/config"
# отключаем дефолтную swaybar (будет waybar)
sed -i '/^bar {/,/^}/ s/^/#/' "$UHOME/.config/sway/config"
cat >> "$UHOME/.config/sway/config" <<'EOF'

# --- наш бар и автозапуск ---
set $mod Mod4                            # Super/Windows; фикс "mod parameter not set"
exec waybar
exec --no-startup-id blueman-applet      # иконка Bluetooth в трее
exec dbus-update-activation-environment WAYLAND_DISPLAY DISPLAY XDG_CURRENT_DESKTOP SWAYSOCK I3SOCK XCURSOR_SIZE XCURSOR_THEME
exec openrc -U gui                       # user-сервисы PipeWire

# блокировка экрана по таймауту
exec swayidle -w timeout 600 'swaylock -f' before-sleep 'swaylock -f'

# хоткеи и питание с клавиатуры
bindsym $mod+question exec ~/.local/bin/show-hotkeys
bindsym $mod+Shift+p exec ~/.local/bin/power-menu
EOF

echo "==> 9. Waybar: трей + список окон + кнопки питания и хоткеев"
mkdir -p "$UHOME/.config/waybar" "$UHOME/.local/bin"
cat > "$UHOME/.config/waybar/config" <<'EOF'
{
  "layer": "top",
  "position": "top",
  "height": 28,
  "modules-left": ["sway/workspaces", "wlr/taskbar"],
  "modules-center": [],
  "modules-right": ["custom/hotkeys", "tray", "pulseaudio", "custom/power", "clock"],
  "sway/workspaces": { "format": "{name}" },
  "wlr/taskbar": { "format": "{title}", "on-click": "activate", "all-outputs": false },
  "tray": { "icon-size": 18, "spacing": 8 },
  "pulseaudio": { "format": "vol {volume}%", "on-click": "pavucontrol" },
  "custom/hotkeys": {
    "format": "hotkeys",
    "tooltip": "Показать все хоткеи",
    "on-click": "/home/user/.local/bin/show-hotkeys"
  },
  "custom/power": {
    "format": "power",
    "tooltip": "Питание: выключить / сон / перезагрузка...",
    "on-click": "/home/user/.local/bin/power-menu"
  },
  "clock": { "format": "{:%d.%m %H:%M}" }
}
EOF
cat > "$UHOME/.config/waybar/style.css" <<'EOF'
* { font-family: "DejaVu Sans", sans-serif; font-size: 13px; }
window#waybar { background: #222; color: #eee; }
#workspaces button.focused { background: #285577; }
#taskbar button { padding: 0 8px; }
#taskbar button.active { background: #285577; }
#custom-hotkeys, #custom-power, #tray, #pulseaudio, #clock { padding: 0 10px; }
#custom-hotkeys:hover, #custom-power:hover { background: #444; }
EOF

echo "==> 10. Скрипт меню питания (кнопка power в баре / $mod+Shift+p)"
cat > "$UHOME/.local/bin/power-menu" <<'EOF'
#!/bin/sh
chosen=$(printf '%s\n' "Выключить" "Перезагрузить" "Сон (suspend)" "Гибернация" \
    "Заблокировать экран" "Выйти из sway" | wmenu -p "Питание:" -i)
case "$chosen" in
    "Выключить")           doas /sbin/poweroff ;;
    "Перезагрузить")       doas /sbin/reboot ;;
    "Сон (suspend)")       doas /usr/bin/powerctl mem ;;
    "Гибернация")          doas /usr/bin/powerctl disk ;;
    "Заблокировать экран") swaylock -f ;;
    "Выйти из sway")       swaymsg exit ;;
esac
EOF

echo "==> 11. Скрипт списка всех хоткеев (кнопка hotkeys рядом с треем / $mod+?)"
cat > "$UHOME/.local/bin/show-hotkeys" <<'EOF'
#!/bin/sh
grep -E '^[[:space:]]*bindsym' "$HOME/.config/sway/config" \
  | sed -e 's/^[[:space:]]*bindsym[[:space:]]*//' \
        -e 's/[[:space:]]\{1,\}exec[[:space:]]\{1,\}/  ->  /' \
  | wmenu -p "Hotkeys:" -l 25
EOF
chmod +x "$UHOME/.local/bin/power-menu" "$UHOME/.local/bin/show-hotkeys"

echo "==> 12. Профиль пользователя"
cat > "$UHOME/.profile" <<'EOF'
export XDG_RUNTIME_DIR="$(mkrundir)"
export XDG_CURRENT_DESKTOP=sway
export MOZ_ENABLE_WAYLAND=1
export QT_QPA_PLATFORM=wayland
export SDL_VIDEODRIVER=wayland
export _JAVA_AWT_WM_NONREPARENTING=1

if [ -z "$WAYLAND_DISPLAY" ] && [ "$(tty)" = "/dev/tty1" ]; then
    exec dbus-run-session -- sway
fi
EOF

echo "==> 13. User-сервисы PipeWire и flathub (от имени user)"
su -l "$USER_NAME" -c 'rc-update -U add pipewire gui;       rc-update -U add pipewire wayland'
su -l "$USER_NAME" -c 'rc-update -U add wireplumber gui;    rc-update -U add wireplumber wayland'
su -l "$USER_NAME" -c 'rc-update -U add pipewire-pulse gui; rc-update -U add pipewire-pulse wayland'
su -l "$USER_NAME" -c 'flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo'
su -l "$USER_NAME" -c 'xdg-user-dirs-update'

chown -R "$USER_NAME:$USER_NAME" "$UHOME"

echo "==> Готово!  # reboot"
echo "    После входа на tty1: waybar сверху, справа 'hotkeys' и 'power' рядом с треем."
