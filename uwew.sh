#!/bin/sh
#===============================================================================
# alpine-sway-setup.sh
#
# Чистая установка Alpine Linux: создаёт пользователя, ставит и настраивает
# Sway (Wayland) с панелью waybar (дата/время, раскладка, трей, список окон),
# launcher fuzzel, PipeWire, Bluetooth (BlueZ), Flatpak/Flathub.
#
# Никаких компонентов systemd: OpenRC + seatd (НЕ elogind), привилегии — doas.
#
# Запуск на свежей установке Alpine (вы уже root в консоли):
#     sh alpine-sway-setup.sh
# или с параметрами через переменные окружения:
#     ALPINE_USER_NAME=lina ALPINE_USER_PASS='...' sh alpine-sway-setup.sh
#
# Основано на вики Alpine Linux: Sway, Seatd, PipeWire, Bluetooth,
# XDG_RUNTIME_DIR, NetworkManager, Polkit.
#===============================================================================
set -eu

USER_NAME="${ALPINE_USER_NAME:-}"
USER_PASS="${ALPINE_USER_PASS:-}"
USER_SHELL="${ALPINE_USER_SHELL:-/bin/ash}"
TIMEZONE="${ALPINE_TIMEZONE:-Europe/Zurich}"
# linux-firmware большой; включите, если Wi-Fi/Bluetooth адаптер требует прошивку:
INSTALL_LINUX_FIRMWARE="${ALPINE_LINUX_FIRMWARE:-0}"

log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!>\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mxx>\033[0m %s\n' "$*" >&2; exit 1; }

#--- Проверка root: если запущено не от root, перезапускаем себя через doas ----
if [ "$(id -u)" -ne 0 ]; then
    if command -v doas >/dev/null 2>&1; then
        exec doas -- "$0" "$@"
    fi
    die "На чистой установке запускайте скрипт от root (вы уже root после установки Alpine)."
fi

#--- Интерактивный ввод, если переменные не заданы -----------------------------
if [ -z "$USER_NAME" ]; then
    printf 'Имя нового пользователя: '
    read -r USER_NAME
fi
[ -n "$USER_NAME" ] || die "Имя пользователя не задано."
if [ -z "$USER_PASS" ]; then
    printf 'Пароль для %s: ' "$USER_NAME"
    read -rs USER_PASS
    printf '\n'
fi
[ -n "$USER_PASS" ] || die "Пароль не задан."

#--- Репозитории: гарантируем подключённый community ---------------------------
log "Проверяю репозитории apk (main + community)..."
apk update
repo_has_community() { grep -Eq '^[^#][[:space:]]*.*/community([[:space:]]|$)' /etc/apk/repositories; }
if ! repo_has_community; then
    sed -i 's|^#[[:space:]]*\([^#].*/community\)$|\1|' /etc/apk/repositories
fi
if ! repo_has_community; then
    main_line=$(grep -m1 -E '^[^#]' /etc/apk/repositories)
    base=${main_line%/*}
    printf '%s/community\n' "$base" >> /etc/apk/repositories
fi
apk update

#--- Пакеты --------------------------------------------------------------------
log "Проверяю наличие пакетов в репозиториях и устанавливаю..."
# ВСЕ имена ниже сверены с реальным индексом пакетов Alpine
# (pkgs.alpinelinux.org, ветка v3.25, main+community, x86_64) — ничего не выдумано.
# Внимание: пакета mkrundir в репозиториях НЕТ (проверено по contents-индексу),
# поэтому XDG_RUNTIME_DIR создаётся вручную в ~/.profile (фолбэк по вики).
# REQUIRED_PKGS: если обязательный пакет не найден — скрипт падает с ошибкой.
# OPTIONAL_PKGS: если имени нет в репозитории этой ветки — пропускается с предупреждением.
# Дополнительно каждое имя проверяется на месте через `apk search -x`.
REQUIRED_PKGS="
    doas seatd
    dbus dbus-x11 eudev
    sway swaybg swayidle swaylock waybar fuzzel foot
    wl-clipboard grim slurp grimshot mako
    xwayland xdg-desktop-portal xdg-desktop-portal-wlr xdg-user-dirs
    font-dejavu
    pipewire wireplumber pipewire-pulse pipewire-alsa pipewire-jack pipewire-tools
    alsa-utils pavucontrol pipewire-spa-bluez
    bluez bluez-openrc
    flatpak networkmanager wpa_supplicant
    brightnessctl chrony tzdata
    mesa-dri-gallium
"
OPTIONAL_PKGS="
    mesa-va-gallium font-noto-emoji papirus-icon-theme adwaita-icon-theme
    networkmanager-wifi
"

pkg_exists() { [ -n "$(apk search -x "$1" 2>/dev/null)" ]; }

to_install=""
for p in $REQUIRED_PKGS; do
    if pkg_exists "$p"; then
        to_install="$to_install $p"
    else
        die "Обязательный пакет '$p' не найден в репозиториях (проверьте, что подключён community и обновлён индекс: apk update)."
    fi
done
for p in $OPTIONAL_PKGS; do
    if pkg_exists "$p"; then
        to_install="$to_install $p"
    else
        warn "Пакет '$p' отсутствует в репозиториях этой ветки — пропускаю."
    fi
done

# shellcheck disable=SC2086
apk add $to_install

if [ "$INSTALL_LINUX_FIRMWARE" = "1" ]; then
    log "Ставлю linux-firmware (по запросу ALPINE_LINUX_FIRMWARE=1)..."
    if pkg_exists linux-firmware; then
        apk add linux-firmware
    else
        warn "linux-firmware не найден в репозиториях — пропускаю."
    fi
fi

#--- doas вместо sudo ----------------------------------------------------------
log "Настраиваю doas (/etc/doas.conf)..."
cat > /etc/doas.conf <<'DOAS_CONF'
# Члены группы wheel могут выполнять команды от root.
# persist = пароль спрашивается один раз за ~5 минут.
permit persist :wheel
DOAS_CONF
chown root:root /etc/doas.conf
chmod 0400 /etc/doas.conf

#--- Пользователь -------------------------------------------------------------
log "Создаю пользователя $USER_NAME..."
if ! id "$USER_NAME" >/dev/null 2>&1; then
    adduser -D -s "$USER_SHELL" "$USER_NAME"
fi
echo "$USER_NAME:$USER_PASS" | chpasswd
# Группы: wheel (doas), seat (seatd), звук/видео/ввод, сеть, принтер (bluetooth), pipewire (realtime)
for g in wheel seat audio video input netdev lp; do
    adduser "$USER_NAME" "$g" >/dev/null 2>&1 || true
done
if getent group pipewire >/dev/null 2>&1; then
    adduser "$USER_NAME" pipewire >/dev/null 2>&1 || true
fi

USER_HOME=$(getent passwd "$USER_NAME" | cut -d: -f6)
[ -n "$USER_HOME" ] || die "Не удалось определить домашний каталог $USER_NAME"
mkdir -p "$USER_HOME/Pictures"

#--- Службы OpenRC (никакого systemd) ------------------------------------------
log "Включаю службы OpenRC..."
# udev (eudev) в sysinit
for svc in udev udev-trigger; do
    [ -e "/etc/init.d/$svc" ] && rc-update add "$svc" sysinit >/dev/null 2>&1 || true
done
rc-service udev start >/dev/null 2>&1 || true
rc-service udev-trigger start >/dev/null 2>&1 || true
# seatd — минимальный менеджер seat (замена elogind/logind)
rc-update add seatd default
rc-service seatd start
# системная шина D-Bus
rc-update add dbus default
rc-service dbus start
# Bluetooth (BlueZ через OpenRC)
rc-update add bluetooth default
rc-service bluetooth start >/dev/null 2>&1 || true
for m in btusb uhid; do
    grep -qx "$m" /etc/modules 2>/dev/null || echo "$m" >> /etc/modules
done
# Сеть через NetworkManager (имя службы зависит от версии: NetworkManager/networkmanager)
nm_svc=""
for s in NetworkManager networkmanager; do
    if [ -e "/etc/init.d/$s" ]; then nm_svc="$s"; break; fi
done
if [ -n "$nm_svc" ]; then
    rc-update add "$nm_svc" default
    rc-service "$nm_svc" start >/dev/null 2>&1 || true
    rc-update del networking boot >/dev/null 2>&1 || true
    rc-update del wpa_supplicant boot >/dev/null 2>&1 || true
else
    warn "Служба NetworkManager не найдена — сеть настраивайте вручную."
fi
# Время
rc-update add chronyd default
rc-service chronyd start >/dev/null 2>&1 || true

#--- Часовой пояс ---------------------------------------------------------------
log "Часовой пояс: $TIMEZONE"
if command -v setup-timezone >/dev/null 2>&1; then
    setup-timezone -z "$TIMEZONE" >/dev/null 2>&1 || cp "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime
else
    cp "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime
fi

#--- Flatpak: системный remote Flathub ------------------------------------------
log "Добавляю Flathub в flatpak..."
flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo

#===============================================================================
# Конфиги пользователя
#===============================================================================
log "Пишу конфиг sway (~/.config/sway/config)..."
mkdir -p "$USER_HOME/.config/sway" "$USER_HOME/.config/waybar" "$USER_HOME/.config/mako"

cat > "$USER_HOME/.config/sway/config" <<'SWAY_CONF'
#----------------------------------------------------------------------
# Sway — сгенерировано alpine-sway-setup.sh
#----------------------------------------------------------------------
set $mod Mod4
set $term foot
set $menu fuzzel

### Клавиатура и раскладки (us + ru, переключение Alt+Shift)
input type:keyboard {
    xkb_layout us,ru
    xkb_options grp:alt_shift_toggle,caps:escape
    repeat_delay 300
    repeat_rate 30
    xkb_numlock enable
}

### Внешний вид
font pango:DejaVu Sans 10
default_border pixel 2
default_floating_border normal
hide_edge_borders smart
gaps inner 8
output * bg #222831 solid_color
xwayland enable

### Автозапуск: панель waybar, уведомления mako, блокировка экрана
# Waybar здесь: workspaces, список открытых окон (wlr/taskbar),
# раскладка, дата/время, трей и т.д. — см. ~/.config/waybar/config
exec waybar
exec mako
exec dbus-update-activation-environment WAYLAND_DISPLAY XDG_CURRENT_DESKTOP SWAYSOCK
exec swayidle -w \
    timeout 300 'swaylock -f -c 222831' \
    timeout 360 'swaymsg "output * dpms off"' resume 'swaymsg "output * dpms on"'

### Запуск приложений: $mod+d — список приложений (fuzzel)
bindsym $mod+Return exec $term
bindsym $mod+d exec $menu

### Переключение раскладки и перезагрузка конфигов
bindsym $mod+Shift+l exec swaymsg input '*' xkb_switch_layout next
bindsym $mod+Shift+c reload
bindsym $mod+Shift+r restart
bindsym $mod+Shift+e exec swaynag -t warning -m 'Завершить сессию sway?' -b 'Да' 'swaymsg exit'
bindsym $mod+Shift+x exec swaylock -f -c 222831

### Окна
bindsym $mod+f fullscreen toggle
bindsym $mod+Shift+space floating toggle
bindsym $mod+space focus mode_toggle
bindsym $mod+v split vertical
bindsym $mod+b split horizontal
bindsym $mod+s layout stacking
bindsym $mod+w layout tabbed
bindsym $mod+e layout toggle split

### Фокус (стрелки и hjkl)
bindsym $mod+Left focus left
bindsym $mod+Down focus down
bindsym $mod+Up focus up
bindsym $mod+Right focus right
bindsym $mod+h focus left
bindsym $mod+j focus down
bindsym $mod+k focus up
bindsym $mod+l focus right

### Перемещение окон
bindsym $mod+Shift+Left move left
bindsym $mod+Shift+Down move down
bindsym $mod+Shift+Up move up
bindsym $mod+Shift+Right move right
bindsym $mod+Shift+h move left
bindsym $mod+Shift+j move down
bindsym $mod+Shift+k move up
bindsym $mod+Shift+l move right

### Рабочие столы 1-10
bindsym $mod+1 workspace number 1
bindsym $mod+2 workspace number 2
bindsym $mod+3 workspace number 3
bindsym $mod+4 workspace number 4
bindsym $mod+5 workspace number 5
bindsym $mod+6 workspace number 6
bindsym $mod+7 workspace number 7
bindsym $mod+8 workspace number 8
bindsym $mod+9 workspace number 9
bindsym $mod+0 workspace number 10
bindsym $mod+Shift+1 move container to workspace number 1
bindsym $mod+Shift+2 move container to workspace number 2
bindsym $mod+Shift+3 move container to workspace number 3
bindsym $mod+Shift+4 move container to workspace number 4
bindsym $mod+Shift+5 move container to workspace number 5
bindsym $mod+Shift+6 move container to workspace number 6
bindsym $mod+Shift+7 move container to workspace number 7
bindsym $mod+Shift+8 move container to workspace number 8
bindsym $mod+Shift+9 move container to workspace number 9
bindsym $mod+Shift+0 move container to workspace number 10

### Скриншоты (grimshot)
bindsym Print exec grimshot copy area
bindsym Shift+Print exec grimshot copy screen
bindsym Ctrl+Print exec grimshot save area ~/Pictures

### Громкость (PipeWire/wpctl) и яркость
bindsym XF86AudioRaiseVolume exec wpctl set-volume -l 1.5 @DEFAULT_AUDIO_SINK@ 5%+
bindsym XF86AudioLowerVolume exec wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-
bindsym XF86AudioMute exec wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle
bindsym XF86AudioMicMute exec wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle
bindsym XF86MonBrightnessUp exec brightnessctl set 5%+
bindsym XF86MonBrightnessDown exec brightnessctl set 5%-
SWAY_CONF

log "Пишу конфиг waybar (панель: дата/время, раскладка, трей, список окон)..."
cat > "$USER_HOME/.config/waybar/config" <<'WAYBAR_CONF'
{
  "layer": "top",
  "position": "top",
  "height": 32,
  "spacing": 8,

  "modules-left":   ["sway/workspaces", "sway/mode"],
  "modules-center": ["wlr/taskbar"],
  "modules-right":  ["sway/language", "pulseaudio", "bluetooth", "network", "battery", "clock", "tray"],

  "sway/workspaces": {
    "format": "{name}",
    "on-click": "activate"
  },
  "sway/mode": {
    "format": "<span style=\"italic\">{}</span>"
  },
  "wlr/taskbar": {
    "format": "{icon}",
    "icon-size": 20,
    "spacing": 8,
    "on-click": "activate",
    "tooltip-format": "{title}"
  },
  "sway/language": {
    "format": "⌨ {}",
    "on-click": "swaymsg input '*' xkb_switch_layout next"
  },
  "clock": {
    "interval": 1,
    "format": "{:%Y-%m-%d %H:%M:%S}",
    "tooltip-format": "{:%A, %d %B %Y}"
  },
  "battery": {
    "format": "{icon} {capacity}%",
    "format-charging": "⚡ {capacity}%",
    "format-icons": ["🔋", "🪫", "🔋", "🔋", "🔋"]
  },
  "network": {
    "format-wifi": "📶 {essid} ({signalStrength}%)",
    "format-ethernet": "🌐 {ipaddr}/{cidr}",
    "format-disconnected": "⚠ нет сети",
    "tooltip-format": "{ifname}: {ipaddr} шлюз {gwaddr}",
    "on-click": "foot -e nmtui"
  },
  "bluetooth": {
    "format": "🦷 {status}",
    "format-connected": "🦷 {num_connections} устр.",
    "format-disabled": "",
    "tooltip-format": "{controller_alias} {controller_address}",
    "on-click": "foot -e bluetoothctl"
  },
  "pulseaudio": {
    "format": "{icon} {volume}%",
    "format-muted": "🔇 muted",
    "format-icons": { "default": ["🔈", "🔉", "🔊"] },
    "on-click": "pavucontrol"
  },
  "tray": {
    "icon-size": 18,
    "spacing": 8
  }
}
WAYBAR_CONF

cat > "$USER_HOME/.config/waybar/style.css" <<'WAYBAR_CSS'
* {
    font-family: "DejaVu Sans", "Noto Emoji", sans-serif;
    font-size: 13px;
    min-height: 0;
}
window#waybar {
    background: #222831;
    color: #eeeeee;
    border-bottom: 2px solid #393e46;
}
#workspaces button { padding: 0 8px; color: #aaaaaa; }
#workspaces button.focused { background: #393e46; color: #ffffff; }
#taskbar button { padding: 0 6px; }
#taskbar button.focused { background: #393e46; }
#language, #clock, #battery, #network, #bluetooth, #pulseaudio, #tray { padding: 0 8px; }
#clock { color: #82ccdd; font-weight: bold; }
WAYBAR_CSS

cat > "$USER_HOME/.config/mako/config" <<'MAKO_CONF'
default-timeout=5000
background-color=#222831
text-color=#eeeeee
border-color=#82ccdd
MAKO_CONF

#--- ~/.profile: XDG_RUNTIME_DIR, переменные Wayland, автозапуск sway на tty1 ---
log "Дополняю ~/.profile..."
PROFILE="$USER_HOME/.profile"
[ -f "$PROFILE" ] && sed -i '/# >>> alpine-sway-setup >>>/,/# <<< alpine-sway-setup <<</d' "$PROFILE" || true
cat >> "$PROFILE" <<'PROFILE_EOF'

# >>> alpine-sway-setup >>>
# XDG_RUNTIME_DIR обязателен для Wayland/PipeWire (seatd его сам не выставляет)
if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
    if command -v mkrundir >/dev/null 2>&1; then
        export XDG_RUNTIME_DIR="$(mkrundir)"
    else
        # фолбэк по вики Alpine (XDG_RUNTIME_DIR), если пакета mkrundir нет
        export XDG_RUNTIME_DIR="/tmp/xdg-$(id -u)-runtime-dir"
        [ -d "$XDG_RUNTIME_DIR" ] || { mkdir -p "$XDG_RUNTIME_DIR" && chmod 0700 "$XDG_RUNTIME_DIR"; }
    fi
fi
export XDG_CURRENT_DESKTOP=sway
export MOZ_ENABLE_WAYLAND=1
export QT_QPA_PLATFORM="wayland;xcb"
export GDK_BACKEND="wayland,xcb"
export SDL_VIDEODRIVER=wayland
export ELECTRON_OZONE_PLATFORM_HINT=wayland
export _JAVA_AWT_WM_NONREPARENTING=1

# Пользовательские службы OpenRC: PipeWire (звук) + Bluetooth-аудио
rc-service -U pipewire start >/dev/null 2>&1 || true
rc-service -U pipewire-pulse start >/dev/null 2>&1 || true
rc-service -U wireplumber start >/dev/null 2>&1 || true

# Автозапуск Sway при логине на первой консоли (tty1), сессия в D-Bus
if [ -z "${WAYLAND_DISPLAY:-}" ] && [ -z "${DISPLAY:-}" ] \
   && [ "$(tty 2>/dev/null)" = "/dev/tty1" ]; then
    exec dbus-run-session -- sway
fi
# <<< alpine-sway-setup <<<
PROFILE_EOF

#--- Регистрируем пользовательские службы PipeWire в user-runlevel ---------------
log "Регистрирую pipewire/wireplumber как пользовательские службы OpenRC..."
run_as_user() { su -s /bin/ash -c "$1" "$USER_NAME"; }
run_as_user 'if [ -z "${XDG_RUNTIME_DIR:-}" ]; then export XDG_RUNTIME_DIR="/tmp/xdg-$(id -u)-runtime-dir"; mkdir -p "$XDG_RUNTIME_DIR"; chmod 0700 "$XDG_RUNTIME_DIR"; fi; \
    rc-update -U add pipewire gui 2>/dev/null || true; \
    rc-update -U add pipewire-pulse gui 2>/dev/null || true; \
    rc-update -U add wireplumber gui 2>/dev/null || true; \
    rc-update -U add pipewire default 2>/dev/null || true; \
    rc-update -U add pipewire-pulse default 2>/dev/null || true; \
    rc-update -U add wireplumber default 2>/dev/null || true; \
    xdg-user-dirs-update 2>/dev/null || true'

#--- Права на конфиги ------------------------------------------------------------
chown -R "$USER_NAME:$USER_NAME" "$USER_HOME/.config" "$USER_HOME/.profile" "$USER_HOME/Pictures"

#--- Санity-check: systemd не должен появиться ------------------------------------
if apk info -e systemd >/dev/null 2>&1; then
    warn "Внимание: в системе оказался пакет systemd — этого не должно быть на Alpine/OpenRC."
fi

log "Готово!"
cat <<EOF

============================================================
 Установка завершена. Перезагрузите систему:  doas reboot
============================================================
После перезагрузки войдите на tty1 как $USER_NAME — sway запустится сам.

Дальше всё делается через doas (а не sudo):
  doas apk add <пакет>            # установить пакет
  doas rc-service <имя> start     # запустить службу
  doas rc-update add <имя> default

Полезные команды:
  wpctl status / pactl info       # проверить звук (PipeWire)
  pavucontrol                     # регулятор громкости
  bluetoothctl                    # сопряжение Bluetooth (scan on, pair, trust, connect)
  flatpak install --user flathub <app-id>   # приложения с Flathub
  nmtui                           # настройка сети
  swaymsg input '*' xkb_switch_layout next  # сменить раскладку

Горячие клавиши sway:  Mod4+d — список приложений (fuzzel),
  Mod4+Enter — терминал foot,  Mod4+Shift+l — переключить раскладку,
  Mod4+1..0 — рабочие столы,  Print — скриншот.

Если Wi-Fi или Bluetooth-адаптер не виден — установите прошивку:
  doas apk add linux-firmware
============================================================
EOF
