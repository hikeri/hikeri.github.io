#!/bin/sh
# Alpine Linux: Sway + Bluetooth + PipeWire + Flatpak + doas, без systemd/PAM
# Основано на wiki.alpinelinux.org (Sway, Wayland, XDG_RUNTIME_DIR)
# Использование: sudo sh alpine-desktop.sh [имя_пользователя]

set -eu

if [ "$(id -u)" -ne 0 ]; then
    echo "Ошибка: запустите скрипт от root" >&2
    exit 1
fi

USER_NAME="${1:-user}"
USER_HOME="/home/$USER_NAME"

echo "==> Репозитории"
sed -i 's|^#\(\s*.*/community\)$|\1|' /etc/apk/repositories
apk update

echo "==> Установка пакетов"
apk add \
    sway \
    seatd seatd-openrc \
    bluez bluez-openrc bluez-alsa \
    pipewire pipewire-pulse pipewire-alsa wireplumber \
    flatpak \
    doas \
    dbus dbus-openrc \
    xdg-user-dirs

echo "==> Пользователь $USER_NAME"
if ! id "$USER_NAME" >/dev/null 2>&1; then
    adduser -D -s /bin/ash "$USER_NAME"
fi
for g in video audio input wheel bluetooth netdev seat; do
    addgroup "$USER_NAME" "$g" 2>/dev/null || true
done
echo "Задайте пароль: passwd $USER_NAME"

echo "==> doas"
printf 'permit %s\n' "$USER_NAME" > /etc/doas.conf
chmod 0400 /etc/doas.conf

echo "==> Сервисы OpenRC"
rc-update add dbus default
rc-update add seatd default
rc-update add bluetoothd default
rc-service dbus start
rc-service seatd start
rc-service bluetoothd start

echo "==> Flatpak: Flathub"
flatpak remote-add --if-not-exists flathub \
    https://dl.flathub.org/repo/flathub.flatpakrepo

echo "==> XDG_RUNTIME_DIR и автозапуск Sway"
# ~/.profile: сниппет прямо со страницы wiki XDG_RUNTIME_DIR ("Initialising manually in /tmp")
cat > "$USER_HOME/.profile" <<'EOF'
# XDG_RUNTIME_DIR (wiki: XDG_RUNTIME_DIR) — в самом верху файла,
# должен быть выставлен ДО старта Wayland-композитора и D-Bus
if test -z "${XDG_RUNTIME_DIR}"; then
    export XDG_RUNTIME_DIR=/tmp/xdg/"$(id -u)"-xdg-runtime-dir
    if ! test -d "${XDG_RUNTIME_DIR}"; then
        mkdir -p "${XDG_RUNTIME_DIR}"
        chmod 0700 "${XDG_RUNTIME_DIR}"
    fi
fi

# Старт Sway при логине на tty1
if [ -z "$WAYLAND_DISPLAY" ] && [ -z "$DISPLAY" ] && [ "$(tty)" = "/dev/tty1" ]; then
    exec "$HOME/bin/startsway"
fi
EOF
chown "$USER_NAME:$USER_NAME" "$USER_HOME/.profile"

# враппер запуска Sway по вики (страница Sway: dbus-run-session + переменные сессии)
install -d -o "$USER_NAME" -g "$USER_NAME" "$USER_HOME/bin"
cat > "$USER_HOME/bin/startsway" <<'EOF'
#!/bin/sh
export XDG_SESSION_TYPE=wayland
export XDG_SESSION_DESKTOP=sway
export XDG_CURRENT_DESKTOP=sway
export MOZ_ENABLE_WAYLAND=1
export QT_QPA_PLATFORM=wayland
export SDL_VIDEODRIVER=wayland
export _JAVA_AWT_WM_NONREPARENTING=1
exec dbus-run-session sway "$@"
EOF
chmod +x "$USER_HOME/bin/startsway"
chown "$USER_NAME:$USER_NAME" "$USER_HOME/bin/startsway"

echo "==> Конфиг Sway"
install -d -o "$USER_NAME" -g "$USER_NAME" "$USER_HOME/.config/sway"
cp /etc/sway/config "$USER_HOME/.config/sway/config"
chown -R "$USER_NAME:$USER_NAME" "$USER_HOME/.config/sway"

cat >> "$USER_HOME/.config/sway/config" <<'EOF'

# D-Bus session environment (wiki: Sway, обязательно при dbus-run-session)
exec dbus-update-activation-environment WAYLAND_DISPLAY DISPLAY XDG_CURRENT_DESKTOP=sway SWAYSOCK I3SOCK XCURSOR_SIZE XCURSOR_THEME

# PipeWire как пользовательские сервисы OpenRC, runlevel gui (wiki: Sway, Alpine >= 3.22)
exec openrc -U gui
EOF
chown "$USER_NAME:$USER_NAME" "$USER_HOME/.config/sway/config"

# PipeWire/wireplumber как user-сервисы в runlevel gui
su - "$USER_NAME" -c 'rc-update add pipewire gui -U'
su - "$USER_NAME" -c 'rc-update add pipewire-pulse gui -U'
su - "$USER_NAME" -c 'rc-update add wireplumber gui -U'

echo "==> XDG-директории"
su - "$USER_NAME" -c 'xdg-user-dirs-update' || true

echo
echo "Готово! Перезагрузите, войдите как $USER_NAME на tty1."
