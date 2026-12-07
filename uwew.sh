#!/bin/sh
# =============================================================================
# setup-alpine-sway.sh
# Настройка Alpine Linux: Sway (Wayland) + PipeWire + Bluetooth + firewalld
# + Flatpak. Всё на OpenRC, без systemd и его компонентов.
#
# Запуск (от root):
#   ./setup-alpine-sway.sh [имя_пользователя]
# Если имя не указано, берётся первый обычный пользователь (uid >= 1000),
# а если таких нет, скрипт спросит имя и создаст нового пользователя
# (с паролем) вместе с его домашним каталогом.
#
# Необязательные переменные окружения:
#   XKB_LAYOUT="us,ru"            раскладка клавиатуры
#   XKB_OPTIONS="grp:alt_shift_toggle"
#   INSTALL_FIRMWARE=1|0          ставить ли linux-firmware (пакет большой)
#   ENABLE_NETWORKMANAGER=1|0     ставить ли NetworkManager
#
# Рассчитано на Alpine 3.22+ (PipeWire как user-сервис OpenRC).
# На более старых версиях см. комментарий в секции PipeWire.
# =============================================================================

set -eu

TARGET_USER="${1:-}"
XKB_LAYOUT="${XKB_LAYOUT:-us,ru}"
XKB_OPTIONS="${XKB_OPTIONS:-grp:alt_shift_toggle}"
INSTALL_FIRMWARE="${INSTALL_FIRMWARE:-1}"
ENABLE_NETWORKMANAGER="${ENABLE_NETWORKMANAGER:-1}"
FLATHUB_URL="https://dl.flathub.org/repo/flathub.flatpakrepo"

# ---------------------------------------------------------------- утилиты ---
C_G=$(printf '\033[1;32m')
C_Y=$(printf '\033[1;33m')
C_R=$(printf '\033[1;31m')
C_0=$(printf '\033[0m')

step() { printf '\n%s==> %s%s\n' "$C_G" "$1" "$C_0"; }
ok()   { printf '%s[ ok ]%s %s\n' "$C_G" "$C_0" "$1"; }
warn() { printf '%s[warn]%s %s\n' "$C_Y" "$C_0" "$1"; }
die()  { printf '%s[FAIL]%s %s\n' "$C_R" "$C_0" "$1" >&2; exit 1; }

# add_svc <сервис> [runlevel]: включить в runlevel, не падая при повторе
add_svc() {
    rc-update add "$1" "${2:-default}" 2>/dev/null || true
}

# ------------------------------------------------------------- проверки -----
[ "$(id -u)" -eq 0 ] || die "запустите скрипт от root"
[ -f /etc/alpine-release ] || die "это не Alpine Linux"

if [ -z "$TARGET_USER" ]; then
    TARGET_USER=$(awk -F: '$3 >= 1000 && $3 < 65534 && $7 !~ /(false|nologin)/ {print $1; exit}' /etc/passwd) || true
    if [ -z "$TARGET_USER" ]; then
        printf 'Обычные пользователи не найдены. Введите имя нового пользователя: '
        read -r TARGET_USER
    fi
fi
[ -n "$TARGET_USER" ] || die "имя пользователя не задано: $0 <имя_пользователя>"
case "$TARGET_USER" in
    ''|*[!a-z_0-9-]*) die "недопустимое имя пользователя: $TARGET_USER" ;;
esac

if id -u "$TARGET_USER" >/dev/null 2>&1; then
    USER_EXISTS=1
else
    USER_EXISTS=0
fi

# --------------------------------------------- 0. создание пользователя ----
if [ "$USER_EXISTS" = "0" ]; then
    step "0. Создание пользователя $TARGET_USER"
    # -D: без пароля (зададим его ниже), домашний каталог создаётся автоматически
    adduser -D "$TARGET_USER"
    # adduser -D оставляет пароль заблокированным, задаём его явно
    if [ -t 0 ]; then
        passwd "$TARGET_USER"
    else
        warn "неинтерактивный запуск: задайте пароль позже командой passwd $TARGET_USER"
    fi
    ok "пользователь $TARGET_USER создан"
fi

USER_HOME=$(awk -F: -v u="$TARGET_USER" '$1 == u {print $6; exit}' /etc/passwd)
[ -n "$USER_HOME" ] && [ -d "$USER_HOME" ] || die "не удалось определить домашний каталог $TARGET_USER"

# --------------------------------------------------- 1. репозитории ---------
step "1. Репозитории: включаем community"
if ! grep -Eq '^[^#].*/community' /etc/apk/repositories 2>/dev/null; then
    sed -i -E 's|^#(https?://.*/community)$|\1|' /etc/apk/repositories
fi
grep -Eq '^[^#].*/community' /etc/apk/repositories \
    || die "не удалось включить community, отредактируйте /etc/apk/repositories"
apk update
apk upgrade
ok "репозитории готовы"

# --------------------------------------------------- 2. базовая система -----
step "2. Базовые компоненты: D-Bus, eudev, seatd, doas"
# dbus-x11 нужен для dbus-launch (сам dbus-run-session уже в пакете dbus)
apk add dbus dbus-x11 seatd doas
if command -v setup-devd >/dev/null 2>&1; then
    setup-devd udev   # ставит eudev и включает udev-сервисы в sysinit
else
    apk add eudev udev-init-scripts-openrc
    add_svc udev sysinit
    add_svc udev-trigger sysinit
fi
add_svc dbus
add_svc seatd
ok "D-Bus, eudev, seatd, doas установлены"

# --------------------------------------------------- 3. графика -------------
step "3. Графика: Mesa, прошивки"
apk add mesa-dri-gallium mesa-va-gallium
if [ "$INSTALL_FIRMWARE" = "1" ]; then
    apk add linux-firmware || warn "linux-firmware не установился, поставьте нужные linux-firmware-* вручную"
fi
ok "графика готова"

# --------------------------------------------------- 4. sway ---------------
step "4. Sway и рабочее окружение"
# Набор пакетов выровнен с официальным setup-desktop sway:
# i3status и wmenu вместо waybar/wofi (стабильнее на Alpine/musl).
# waybar и wofi при желании ставятся отдельно: apk add waybar wofi
apk add sway swaylock swaylockd swayidle swaybg xwayland \
    foot wmenu i3status \
    grim slurp wl-clipboard brightnessctl \
    font-dejavu font-awesome \
    xdg-desktop-portal xdg-desktop-portal-wlr xdg-desktop-portal-gtk \
    polkit polkit-gnome util-linux-login
ok "sway и комплектующие установлены"

# --------------------------------------------------- 5. pipewire ------------
step "5. PipeWire (звук, видео, screensharing)"
apk add pipewire wireplumber pipewire-pulse pipewire-alsa pipewire-jack \
    pipewire-tools pipewire-spa-bluez \
    pavucontrol pulseaudio-utils alsa-utils
# realtime-приоритеты: Alpine по умолчанию без PAM, поэтому используем rtkit
if apk add rtkit 2>/dev/null; then
    for s in rtkit-daemon rtkit; do
        [ -e "/etc/init.d/$s" ] && add_svc "$s"
    done
fi
ok "pipewire установлен"

# --------------------------------------------------- 6. bluetooth ----------
step "6. Bluetooth (BlueZ + аудио через PipeWire)"
apk add bluez bluez-openrc blueman pipewire-spa-bluez
add_svc bluetooth
# модуль uinput нужен для кнопок на BT-гарнитурах (AVRCP)
if ! grep -qw uinput /etc/modules 2>/dev/null; then
    echo uinput >> /etc/modules
fi
ok "bluetooth готов"

# --------------------------------------------------- 7. firewalld ----------
step "7. firewalld (firewall на базе nftables)"
apk add firewalld
add_svc firewalld
# если настройка идёт по SSH, заранее разрешаем ssh, чтобы не потерять доступ
if [ -n "${SSH_CLIENT:-}${SSH_CONNECTION:-}" ]; then
    command -v firewall-offline-cmd >/dev/null 2>&1 \
        && firewall-offline-cmd --zone=public --add-service=ssh || true
    warn "вы работаете по SSH: сервис ssh добавлен в зону public"
fi
ok "firewalld установлен"

# --------------------------------------------------- 8. flatpak ------------
step "8. Flatpak + Flathub"
apk add flatpak
flatpak remote-add --if-not-exists flathub "$FLATHUB_URL"
ok "flatpak готов (репозиторий flathub подключён)"

# --------------------------------------------------- 9. сеть (опция) ------
if [ "$ENABLE_NETWORKMANAGER" = "1" ]; then
    step "9. NetworkManager (необязательный блок, ENABLE_NETWORKMANAGER=0 чтобы пропустить)"
    apk add networkmanager networkmanager-wifi networkmanager-tui
    add_svc networkmanager
    ok "networkmanager установлен"
fi

# --------------------------------------------------- 10. группы ------------
step "10. Группы пользователя $TARGET_USER"
for grp in wheel video input audio seat netdev plugdev rtkit pipewire; do
    addgroup "$TARGET_USER" "$grp" 2>/dev/null || true
done
ok "группы назначены"

# --------------------------------------------------- 11. XDG_RUNTIME_DIR ---
step "11. XDG_RUNTIME_DIR для пользовательских сервисов OpenRC"
cat > /etc/profile.d/xdg.sh <<'EOF'
# XDG_RUNTIME_DIR нужен PipeWire и другим user-сервисам OpenRC.
# Без logind создаём каталог вручную.
if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
    XDG_RUNTIME_DIR="/tmp/$(id -u)-runtime-dir"
    export XDG_RUNTIME_DIR
    mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null || true
    chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true
fi
EOF
chmod 644 /etc/profile.d/xdg.sh
ok "/etc/profile.d/xdg.sh создан"

# --------------------------------------------------- 12. polkit -----------
step "12. polkit: правило, совместимое с seatd"
# seatd не ведёт session tracking, поэтому правила с subject.active не работают.
# Разрешаем группе wheel выполнять действия polkit без пароля.
# Для более строгой политики замените YES на AUTH_ADMIN.
mkdir -p /etc/polkit-1/rules.d
cat > /etc/polkit-1/rules.d/49-seatd-wheel.rules <<'EOF'
/* Прагматичное правило для однопользовательского десктопа с seatd:
   члены wheel получают YES по всем действиям polkit. */
polkit.addRule(function(action, subject) {
    if (subject.isInGroup("wheel")) {
        return polkit.Result.YES;
    }
});
EOF
ok "правило polkit установлено"

# --------------------------------------------------- 13. doas --------------
step "13. doas: конфигурация для группы wheel (установлен на шаге 2)"
mkdir -p /etc/doas.d
if [ ! -f /etc/doas.d/doas.conf ]; then
    echo "permit persist :wheel" > /etc/doas.d/doas.conf
fi
ok "doas настроен"

# --------------------------------------------------- 14. user-сервисы ------
step "14. Пользовательские сервисы OpenRC: pipewire, wireplumber, pipewire-pulse"
# Начиная с Alpine 3.22 PipeWire запускается как user-сервис OpenRC.
# ВАЖНО: каталог runlevel должен существовать ДО rc-update,
# иначе сервисы не добавятся. Команды выполняются от имени пользователя
# без doas (иначе ошибка "XDG_RUNTIME_DIR unset").
# Проверка после запуска sway: rc-status -Ur (runlevel должен быть wayland)
mkdir -p "$USER_HOME/.config/rc/runlevels/wayland"
RC_CONF="$USER_HOME/.config/rc/rc.conf"
if [ ! -f "$RC_CONF" ]; then
    printf 'rc_env_allow="WAYLAND_DISPLAY"\n' > "$RC_CONF"
elif ! grep -q '^rc_env_allow' "$RC_CONF"; then
    printf 'rc_env_allow="WAYLAND_DISPLAY"\n' >> "$RC_CONF"
fi
chown -R "$TARGET_USER:$TARGET_USER" "$USER_HOME/.config/rc"
su - "$TARGET_USER" -c '
    rc-update -U add pipewire wayland
    rc-update -U add wireplumber wayland
    rc-update -U add pipewire-pulse wayland
'
ok "user-сервисы pipewire включены (запустятся вместе со sway)"

# --------------------------------------------------- 15. конфиг sway -------
step "15. Базовая конфигурация Sway"
SWAY_CONF_DIR="$USER_HOME/.config/sway"
mkdir -p "$SWAY_CONF_DIR"
if [ -f "$SWAY_CONF_DIR/config" ]; then
    SWAY_CONF="$SWAY_CONF_DIR/config.alpine-new"
    warn "конфиг sway уже существует, новый пример сохранён как $SWAY_CONF"
else
    SWAY_CONF="$SWAY_CONF_DIR/config"
fi
cat > "$SWAY_CONF" <<'EOF'
# Базовая конфигурация Sway (сгенерирована setup-скриптом).
# Полная документация: man 5 sway

set $mod Mod4
set $term foot
set $menu wmenu-run
set $lock swaylock -f -c 000000

### Клавиатура
input * {
    xkb_layout __XKB_LAYOUT__
    xkb_options __XKB_OPTIONS__
}

### Оформление
font pango:monospace 10
gaps inner 6
client.focused #2f343f #4c566a #eceff4 #eceff4 #4c566a
output * bg #1e1e2e solid_color

### Автозапуск
# передаём окружение Wayland в D-Bus (нужно для xdg-desktop-portal)
exec dbus-update-activation-environment WAYLAND_DISPLAY DISPLAY XDG_CURRENT_DESKTOP=sway SWAYSOCK I3SOCK XCURSOR_SIZE XCURSOR_THEME
# пользовательские сервисы OpenRC (pipewire, wireplumber, pipewire-pulse)
# в runlevel wayland; на старых руководствах он назывался gui
exec openrc -U wayland
# агент polkit
exec /usr/lib/polkit-1/polkit-gnome-authentication-agent-1

### Блокировка экрана и энергосбережение
exec swayidle -w \
    timeout 600 '$lock' \
    timeout 900 'swaymsg "output * power off"' \
    resume 'swaymsg "output * power on"' \
    before-sleep '$lock'

### Строка состояния
# i3status: официально поддерживаемый вариант для sway на Alpine.
# Если предпочитаете waybar (может падать на musl), замените блок на:
#   bar { position top; swaybar_command waybar }
bar {
    position top
    status_command i3status
}

### Горячие клавиши
bindsym $mod+Return exec $term
bindsym $mod+d exec $menu
bindsym $mod+Shift+q kill
bindsym $mod+Shift+c reload
bindsym $mod+Shift+e exec swaynag -t warning -m 'Выйти из Sway?' -b 'Да' 'swaymsg exit'
floating_modifier $mod

bindsym $mod+Left focus left
bindsym $mod+Down focus down
bindsym $mod+Up focus up
bindsym $mod+Right focus right
bindsym $mod+Shift+Left move left
bindsym $mod+Shift+Down move down
bindsym $mod+Shift+Up move up
bindsym $mod+Shift+Right move right

bindsym $mod+b splith
bindsym $mod+v splitv
bindsym $mod+f fullscreen
bindsym $mod+s layout stacking
bindsym $mod+w layout tabbed
bindsym $mod+e layout toggle split
bindsym $mod+space focus mode_toggle
bindsym $mod+a focus parent

bindsym $mod+1 workspace 1
bindsym $mod+2 workspace 2
bindsym $mod+3 workspace 3
bindsym $mod+4 workspace 4
bindsym $mod+5 workspace 5
bindsym $mod+Shift+1 move container to workspace 1
bindsym $mod+Shift+2 move container to workspace 2
bindsym $mod+Shift+3 move container to workspace 3
bindsym $mod+Shift+4 move container to workspace 4
bindsym $mod+Shift+5 move container to workspace 5

mode "resize" {
    bindsym Left resize shrink width 10px
    bindsym Down resize grow height 10px
    bindsym Up resize shrink height 10px
    bindsym Right resize grow width 10px
    bindsym Return mode "default"
    bindsym Escape mode "default"
}
bindsym $mod+r mode "resize"

### Мультимедиа
bindsym XF86AudioRaiseVolume exec pactl set-sink-volume @DEFAULT_SINK@ +5%
bindsym XF86AudioLowerVolume exec pactl set-sink-volume @DEFAULT_SINK@ -5%
bindsym XF86AudioMute exec pactl set-sink-mute @DEFAULT_SINK@ toggle
bindsym XF86MonBrightnessUp exec brightnessctl set +5%
bindsym XF86MonBrightnessDown exec brightnessctl set 5%-

### Скриншоты
bindsym Print exec grim ~/Pictures/screenshot-$(date +%Y%m%d-%H%M%S).png
bindsym $mod+Print exec grim -g "$(slurp)" ~/Pictures/screenshot-$(date +%Y%m%d-%H%M%S).png
EOF
sed -i "s|__XKB_LAYOUT__|$XKB_LAYOUT|; s|__XKB_OPTIONS__|$XKB_OPTIONS|" "$SWAY_CONF"
chown -R "$TARGET_USER:$TARGET_USER" "$USER_HOME/.config"
ok "конфигурация sway записана"

# --------------------------------------------------- 16. обёртка запуска ---
step "16. Обёртка запуска /usr/local/bin/sway-session"
cat > /usr/local/bin/sway-session <<'EOF'
#!/bin/sh
# Запуск Sway с D-Bus-сессией.
# Войдите под своим пользователем в TTY и выполните: sway-session
if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
    XDG_RUNTIME_DIR="/tmp/$(id -u)-runtime-dir"
    export XDG_RUNTIME_DIR
    mkdir -p "$XDG_RUNTIME_DIR" && chmod 700 "$XDG_RUNTIME_DIR"
fi
exec dbus-run-session -- sway "$@"
EOF
chmod 755 /usr/local/bin/sway-session
ok "обёртка sway-session создана"

# --------------------------------------------------- 17. запуск сервисов ---
step "17. Запуск сервисов прямо сейчас"
# официальный setup-desktop убирает acpid на десктопе
rc-update del acpid 2>/dev/null || true
for svc in dbus seatd bluetooth firewalld; do
    rc-service "$svc" start >/dev/null 2>&1 \
        || warn "не удалось запустить $svc сейчас, проверьте после перезагрузки"
done
if [ "$ENABLE_NETWORKMANAGER" = "1" ]; then
    rc-service networkmanager start >/dev/null 2>&1 \
        || warn "networkmanager не запустился сейчас, проверьте после перезагрузки"
fi

# --------------------------------------------------- итог ------------------
printf '\n%s================================================%s\n' "$C_G" "$C_0"
printf 'Готово. Что делать дальше:\n\n'
printf '  1. Перезагрузитесь или перезайдите в систему\n'
printf '     (нужны новые группы и /etc/profile.d/xdg.sh).\n'
printf '  2. В TTY под пользователем %s выполните:\n' "$TARGET_USER"
printf '         sway-session\n'
printf '  3. Проверка звука:      wpctl status\n'
printf '     Подключение Bluetooth: bluetoothctl (или blueman-manager)\n'
printf '     Проверка firewall:    firewall-cmd --state\n'
printf '     Установка из Flathub:  flatpak install flathub <app-id>\n\n'
printf 'Замечания:\n'
printf '  - PipeWire стартует как user-сервис OpenRC при запуске sway\n'
printf '    (exec openrc -U wayland в конфиге). Проверка: rc-status -Ur\n'
printf '  - Для входа в графу без TTY можно поставить greetd:\n'
printf '    apk add greetd && rc-update add greetd\n'
printf '  - Если firewalld блокирует что-то нужное:\n'
printf '    firewall-cmd --permanent --add-service=<имя> && firewall-cmd --reload\n'
printf '\n%s================================================%s\n' "$C_G" "$C_0"
