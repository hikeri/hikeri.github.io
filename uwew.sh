#!/bin/sh
# Alpine Linux: Sway + Bluetooth + PipeWire + Flatpak + doas, без systemd
# Использование: sudo sh alpine-desktop.sh [имя_пользователя]

set -eu

if [ "$(id -u)" -ne 0 ]; then
    echo "Ошибка: запустите скрипт от root" >&2
    exit 1
fi

USER_NAME="${1:-user}"
USER_HOME="/home/$USER_NAME"

echo "==> Обновление репозиториев"
# включаем community-репозиторий, если закомментирован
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
    xdg-user-dirs \
    linux-firmware

echo "==> Создание пользователя $USER_NAME"
if ! id "$USER_NAME" >/dev/null 2>&1; then
    adduser -D -s /bin/ash "$USER_NAME"
fi
# группы для видео, звука, ввода, привилегий и bluetooth
for g in video audio input wheel bluetooth netdev; do
    addgroup "$USER_NAME" "$g" 2>/dev/null || true
done
echo "Задайте пароль: passwd $USER_NAME"

echo "==> Настройка doas (замена sudo)"
printf 'permit %s\n' "$USER_NAME" > /etc/doas.conf
chmod 0400 /etc/doas.conf

echo "==> Сервисы OpenRC (никакого systemd/elogind)"
rc-update add dbus default
rc-update add seatd default
rc-update add bluetoothd default
rc-service dbus start
rc-service seatd start
rc-service bluetoothd start

echo "==> Flatpak: репозиторий Flathub"
flatpak remote-add --if-not-exists flathub \
    https://dl.flathub.org/repo/flathub.flatpakrepo

echo "==> Конфиг Sway для пользователя"
install -d -o "$USER_NAME" -g "$USER_NAME" "$USER_HOME/.config/sway"
cp /etc/sway/config "$USER_HOME/.config/sway/config"
chown -R "$USER_NAME:$USER_NAME" "$USER_HOME/.config/sway"

# автозапуск PipeWire/WirePlumber внутри сессии Sway
cat >> "$USER_HOME/.config/sway/config" <<'EOF'

# PipeWire (аудио) — без systemd
exec pipewire
exec wireplumber
exec pipewire-pulse
EOF
chown "$USER_NAME:$USER_NAME" "$USER_HOME/.config/sway/config"

echo "==> Автозапуск Sway с сессионной шиной D-Bus при входе на tty1"
cat >> "$USER_HOME/.profile" <<'EOF'

# Старт Sway при логине на консоли (dbus-run-session создаёт сессионную шину)
if [ -z "$WAYLAND_DISPLAY" ] && [ -z "$DISPLAY" ] && [ "$(tty)" = "/dev/tty1" ]; then
    exec dbus-run-session sway
fi
EOF
chown "$USER_NAME:$USER_NAME" "$USER_HOME/.profile"

echo "==> XDG-директории пользователя"
su - "$USER_NAME" -c 'xdg-user-dirs-update' || true

echo
echo "Готово! Перезагрузите систему, войдите как $USER_NAME на tty1."
echo "Bluetooth: pairing — через bluetoothctl. Flatpak: flatpak install flathub <app>."
