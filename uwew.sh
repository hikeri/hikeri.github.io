#!/bin/sh
# =============================================================================
# Alpine Linux: Sway + Bluetooth + PipeWire + Flatpak + doas + user "user"
# Только OpenRC. Без systemd/elogind (используется seatd).
# Запускать от root на свежей установке Alpine:  # sh setup-sway.sh
# =============================================================================
set -eu

USER_NAME="user"
# Пароль можно задать здесь или оставить пустым — тогда скрипт спросит:
USER_PASSWORD="${USER_PASSWORD:-}"

[ "$(id -u)" -eq 0 ] || { echo "ОШИБКА: запускай от root"; exit 1; }

echo "==> 1. Подключаем репозиторий community"
if ! grep -q '/community' /etc/apk/repositories; then
    sed -i -e 's|^\(https\?://[^ ]*/alpine/[^/]*\)/main$|\1/main\n\1/community|' \
        /etc/apk/repositories
    grep -q '/community' /etc/apk/repositories || \
        echo "https://dl-cdn.alpinelinux.org/alpine/latest-stable/community" \
        >> /etc/apk/repositories
fi
apk update

echo "==> 2. Устанавливаем пакеты"
# sway + базовый набор; seatd (НЕ elogind); dbus; polkit (НЕ polkit-elogind);
# eudev; bluez; pipewire + wireplumber; flatpak; doas; mkrundir (XDG_RUNTIME_DIR
# без PAM/elogind); xdg-порталы для screenshare в sway
apk add \
    sway xwayland wmenu swaylock swaylockd swaybg swayidle grim wl-clipboard \
    i3status font-dejavu \
    seatd dbus dbus-x11 polkit \
    eudev udev-init-scripts \
    bluez bluez-openrc \
    pipewire pipewire-pulse pipewire-alsa pipewire-spa-bluez wireplumber \
    flatpak doas mkrundir \
    xdg-desktop-portal xdg-desktop-portal-wlr xdg-desktop-portal-gtk \
    xdg-user-dirs
# Для Bluetooth-адаптеров может понадобиться прошивка:
# apk add linux-firmware

echo "==> 3. Создаём пользователя '$USER_NAME'"
if ! id "$USER_NAME" >/dev/null 2>&1; then
    adduser -D -s /bin/ash "$USER_NAME"
fi
if [ -n "$USER_PASSWORD" ]; then
    echo "$USER_NAME:$USER_PASSWORD" | chpasswd
else
    passwd "$USER_NAME"
fi

echo "==> 4. Группы пользователя"
# wheel — для doas; seat — доступ к устройствам через seatd;
# lp — bluetooth (по вики); video/audio/input — периферия; pipewire — RT-приоритеты
for g in wheel seat video audio input netdev lp disk storage bluetooth pipewire; do
    addgroup "$USER_NAME" "$g" 2>/dev/null || true
done

echo "==> 5. Настраиваем doas"
cat > /etc/doas.conf <<EOF
permit nopass $USER_NAME as root
EOF
chown root:root /etc/doas.conf
chmod 0600 /etc/doas.conf

echo "==> 6. Модули ядра (btusb, uhid) на автозагрузку"
echo "btusb" > /etc/modules-load.d/btusb.conf
echo "uhid"  > /etc/modules-load.d/uhid.conf

echo "==> 7. System-сервисы OpenRC (start at boot)"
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
cat >> "$UHOME/.config/sway/config" <<'EOF'

# D-Bus переменные для порталов и screenshare
exec dbus-update-activation-environment WAYLAND_DISPLAY DISPLAY XDG_CURRENT_DESKTOP SWAYSOCK I3SOCK XCURSOR_SIZE XCURSOR_THEME
# User-сервисы OpenRC (PipeWire и др.) в gui runlevel
exec openrc -U gui
EOF

echo "==> 9. Профиль пользователя (XDG_RUNTIME_DIR через mkrundir, автостарт sway на tty1)"
cat > "$UHOME/.profile" <<'EOF'
export XDG_RUNTIME_DIR="$(mkrundir)"
export XDG_CURRENT_DESKTOP=sway
export MOZ_ENABLE_WAYLAND=1
export QT_QPA_PLATFORM=wayland
export SDL_VIDEODRIVER=wayland
export _JAVA_AWT_WM_NONREPARENTING=1

# Автозапуск sway при логине на первой консоли
if [ -z "$WAYLAND_DISPLAY" ] && [ "$(tty)" = "/dev/tty1" ]; then
    exec dbus-run-session -- sway
fi
EOF

echo "==> 10. User-сервисы PipeWire и Flatpak (от имени пользователя)"
su -l "$USER_NAME" -c 'rc-update -U add pipewire gui;        rc-update -U add pipewire wayland'
su -l "$USER_NAME" -c 'rc-update -U add wireplumber gui;     rc-update -U add wireplumber wayland'
su -l "$USER_NAME" -c 'rc-update -U add pipewire-pulse gui;  rc-update -U add pipewire-pulse wayland'
su -l "$USER_NAME" -c 'flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo'
su -l "$USER_NAME" -c 'xdg-user-dirs-update'

chown -R "$USER_NAME:$USER_NAME" "$UHOME"

echo "==> Готово. Перезагрузись:  # reboot"
echo "    После загрузки войди как '$USER_NAME' на tty1 — sway запустится автоматически."
