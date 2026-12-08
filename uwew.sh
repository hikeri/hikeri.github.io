#!/bin/sh
# Alpine Linux: Sway + Bluetooth + PipeWire + Flatpak + doas, без systemd/PAM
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

echo "==> XDG_RUNTIME_DIR: каталог при загрузке + переменная для всех шеллов"
# 1. /run — tmpfs, поэтому /run/user/<uid> создаём на каждом старте через OpenRC local
install -d /etc/local.d
cat > /etc/local.d/xdg-runtime.start <<EOF
#!/bin/sh
uid=\$(id -u "$USER_NAME")
mkdir -p "/run/user/\$uid"
chown "$USER_NAME:$USER_NAME" "/run/user/\$uid"
chmod 0700 "/run/user/\$uid"
EOF
chmod +x /etc/local.d/xdg-runtime.start
rc-update add local default

# 2. переменная для любого login shell любого пользователя (/etc/profile читает /etc/profile.d)
cat > /etc/profile.d/xdg-runtime.sh <<'EOF'
if [ -z "${XDG_RUNTIME_DIR}" ]; then
    export XDG_RUNTIME_DIR=/run/user/$(id -u)
fi
EOF
chmod 0644 /etc/profile.d/xdg-runtime.sh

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

echo "==> Автозапуск Sway"
# враппер с защитой: XDG_RUNTIME_DIR выставится, даже если шелл его не дал
install -d -o "$USER_NAME" -g "$USER_NAME" "$USER_HOME/bin"
cat > "$USER_HOME/bin/startsway" <<'EOF'
#!/bin/sh
if [ -z "${XDG_RUNTIME_DIR}" ]; then
    export XDG_RUNTIME_DIR=/run/user/$(id -u)
fi
if ! [ -d "${XDG_RUNTIME_DIR}" ]; then
    mkdir -p "${XDG_RUNTIME_DIR}" 2>/dev/null || {
        export XDG_RUNTIME_DIR=/tmp/xdg-"$(id -u)"
        mkdir -p "${XDG_RUNTIME_DIR}"
    }
    chmod 0700 "${XDG_RUNTIME_DIR}" 2>/dev/null || true
fi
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
chown -R "$USER_NAME:$USER_NAME" "$USER_HOME/bin"

cat > "$USER_HOME/.profile" <<'EOF'
if [ -z "$WAYLAND_DISPLAY" ] && [ -z "$DISPLAY" ] && [ "$(tty)" = "/dev/tty1" ]; then
    exec "$HOME/bin/startsway"
fi
EOF
chown "$USER_NAME:$USER_NAME" "$USER_HOME/.profile"

echo "==> Конфиг Sway"
install -d -o "$USER_NAME" -g "$USER_NAME" "$USER_HOME/.config/sway"
cp /etc/sway/config "$USER_HOME/.config/sway/config"
chown -R "$USER_NAME:$USER_NAME" "$USER_HOME/.config/sway"

cat >> "$USER_HOME/.config/sway/config" <<'EOF'

# D-Bus session environment (обязательно при dbus-run-session)
exec dbus-update-activation-environment WAYLAND_DISPLAY DISPLAY XDG_CURRENT_DESKTOP=sway SWAYSOCK I3SOCK XCURSOR_SIZE XCURSOR_THEME

# PipeWire как пользовательские сервисы OpenRC (runlevel gui)
exec openrc -U gui
EOF
chown "$USER_NAME:$USER_NAME" "$USER_HOME/.config/sway/config"

su - "$USER_NAME" -c 'rc-update add pipewire gui -U'
su - "$USER_NAME" -c 'rc-update add pipewire-pulse gui -U'
su - "$USER_NAME" -c 'rc-update add wireplumber gui -U'

echo "==> XDG-директории"
su - "$USER_NAME" -c 'xdg-user-dirs-update' || true

echo
echo "Готово! Перезагрузите систему и войдите как $USER_NAME на tty1."
