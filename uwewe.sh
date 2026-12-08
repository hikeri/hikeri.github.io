#!/bin/sh
# =============================================================================
# Добавляет в status bar sway: трей (BT/звук/батарея/сеть), список окон,
# меню питания, кнопку хоткеев. Без новых пакетов, только скрипты.
# Запуск: от root  ->  sh enhance-bar.sh
# =============================================================================
set -eu

USER_NAME="user"
UHOME="/home/$USER_NAME"
CONF="$UHOME/.config/sway"
mkdir -p "$CONF"

# ---------------------------------------------------------------- bar.sh
cat > "$CONF/bar.sh" <<'BARSH'
#!/bin/sh
# Status bar: i3status + свои блоки. Клики i3bar приходят на stdin этого скрипта.
CONF="$HOME/.config/sway"
U=$(id -u)

jstr() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

dispatch_click() {
    line="$1"
    name=$(printf '%s' "$line" | sed -n 's/.*"name":"\([^"]*\)".*/\1/p')
    btn=$(printf '%s' "$line"  | sed -n 's/.*"button":\([0-9]*\).*/\1/p')
    [ -n "$name" ] || return 0
    [ "$btn" = "1" ] || return 0
    case "$name" in
        power)   setsid "$CONF/powermenu.sh"  >/dev/null 2>&1 & ;;
        hotkeys) setsid "$CONF/hotkeys.sh"    >/dev/null 2>&1 & ;;
        bt)      setsid "$CONF/bluetoothmenu.sh" >/dev/null 2>&1 & ;;
        vol)     setsid "$CONF/volmenu.sh"    >/dev/null 2>&1 & ;;
        apps)    setsid "$CONF/taskmenu.sh"   >/dev/null 2>&1 & ;;
        task-*)  swaymsg "[con_id=${name#task-}] focus" >/dev/null 2>&1 & ;;
    esac
}
( while IFS= read -r line; do dispatch_click "$line"; done ) &

bt_state() {
    f="/tmp/.swaybar-bt-$U"
    now=$(date +%s); old=$(cat "$f.ts" 2>/dev/null || echo 0)
    if [ $((now - old)) -lt 10 ] && [ -f "$f" ]; then cat "$f"; return; fi
    on=$(bluetoothctl show 2>/dev/null | sed -n 's/.*Powered: \([a-z]*\).*/\1/p')
    n=$(bluetoothctl devices Connected 2>/dev/null | grep -c '^Device')
    echo "${on:-off}|$n" | tee "$f"; echo "$now" > "$f.ts"
}
vol_state() {
    out=$(wpctl get_volume @DEFAULT_AUDIO_SINK@ 2>/dev/null) || { echo "off|--"; return; }
    p=$(printf '%s' "$out" | awk '{printf "%d", int($2*100+0.5)}')
    case "$out" in *"[MUTED]"*) echo "mute|$p" ;; *) echo "on|$p" ;; esac
}
bat_state() {
    for d in /sys/class/power_supply/BAT*; do
        [ -e "$d" ] || continue
        cap=$(cat "$d/capacity" 2>/dev/null); st=$(cat "$d/status" 2>/dev/null)
        [ "$st" = "Charging" ] && st="+" || st=""
        echo "$cap$st"; return
    done
    echo ""
}
net_state() {
    ip=$(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)
    echo "${ip:-offline}"
}
task_blocks() {
    swaymsg -t get_windows -r 2>/dev/null | sed 's/},{/}\n{/g' | \
    while IFS= read -r chunk; do
        case "$chunk" in *app_id*|*window_properties*) ;; *) continue ;; esac
        id=$(printf '%s' "$chunk" | grep -o '"id":[0-9]*' | head -n1 | cut -d: -f2)
        name=$(printf '%s' "$chunk" | grep -o '"name":"[^"]*"' | head -n1 | sed 's/^"name":"//; s/"$//')
        [ -n "$id" ] && [ -n "$name" ] || continue
        short=$(jstr "$(printf '%s' "$name" | cut -c1-24)")
        if printf '%s' "$chunk" | grep -q '"focused":true'; then
            printf '{"name":"task-%s","full_text":" %s ","color":"#50fa7b","background":"#44475a","separator":false},' "$id" "$short"
        else
            printf '{"name":"task-%s","full_text":" %s ","separator":false},' "$id" "$short"
        fi
    done | sed 's/,$//'
}
gen_extra() {
    b=""
    add() { if [ -z "$b" ]; then b="$1"; else b="$b,$1"; fi; }
    add '{"name":"power","full_text":" PWR ","color":"#ff5555","separator":false}'
    add '{"name":"hotkeys","full_text":" KEYS ","color":"#8be9fd","separator":false}'
    add '{"name":"apps","full_text":" ☰ окна ","color":"#bd93f9","separator":false}'
    bt=$(bt_state); bt_on=${bt%%|*}; bt_n=${bt##*|}
    if [ "$bt_on" = "yes" ]; then add "$(printf '{"name":"bt","full_text":" BT:%s ","color":"#50fa7b","separator":false}' "$bt_n")"
    else add '{"name":"bt","full_text":" BT:off ","color":"#6272a4","separator":false}'; fi
    vol=$(vol_state); vol_m=${vol%%|*}; vol_p=${vol##*|}
    if [ "$vol_m" = "mute" ]; then add "$(printf '{"name":"vol","full_text":" VOL:mut %s%% ","color":"#ff5555","separator":false}' "$vol_p")"
    elif [ "$vol_m" = "off" ]; then add '{"name":"vol","full_text":" VOL:-- ","color":"#6272a4","separator":false}'
    else add "$(printf '{"name":"vol","full_text":" VOL:%s%% ","color":"#f1fa8c","separator":false}' "$vol_p")"; fi
    bat=$(bat_state)
    [ -n "$bat" ] && add "$(printf '{"name":"bat","full_text":" BAT %s%% ","color":"#f8f8f2","separator":false}' "$bat")"
    add "$(printf '{"name":"net","full_text":" NET %s ","color":"#bd93f9","separator":false}' "$(net_state)")"
    tb=$(task_blocks); [ -n "$tb" ] && add "$tb"
    printf '%s' "$b"
}

i3status -c "$CONF/i3status.conf" 2>/dev/null | {
    IFS= read -r hdr
    echo '{"version":1,"click_events":true}'
    IFS= read -r arr
    echo "$arr"
    while IFS= read -r line; do
        case "$line" in
            \[*\],) f="${line%,}"; f="${f%?}"; echo "$f,$(gen_extra)]," ;;
            \[*\])  f="${line%?}"; echo "$f,$(gen_extra)]" ;;
            *)      echo "$line" ;;
        esac
    done
}
BARSH

# ---------------------------------------------------------------- powermenu.sh
cat > "$CONF/powermenu.sh" <<'EOF'
#!/bin/sh
choice=$(printf '%s\n' \
    "Выключить компьютер" \
    "Перезагрузить" \
    "Сон (suspend в RAM)" \
    "Заблокировать экран" \
    "Выйти из sway" | wmenu -p "Питание:")
case "$choice" in
    "Выключить компьютер") doas poweroff ;;
    "Перезагрузить")       doas reboot ;;
    "Сон (suspend в RAM)") doas sh -c 'echo mem > /sys/power/state' ;;
    "Заблокировать экран") swaylock -f ;;
    "Выйти из sway")       swaymsg exit ;;
esac
EOF

# ---------------------------------------------------------------- hotkeys.sh
cat > "$CONF/hotkeys.sh" <<'EOF'
#!/bin/sh
# Хоткеи берутся прямо из конфига sway; выбранный хоткей копируется в буфер (wl-copy).
nsel=$(grep -E '^bindsym' "$HOME/.config/sway/config" | sed 's/^bindsym //' \
      | wmenu -l 25 -p "Хоткеи sway (клик = копировать в буфер):")
[ -n "$nsel" ] && printf '%s' "$nsel" | wl-copy
EOF

# ---------------------------------------------------------------- bluetoothmenu.sh
cat > "$CONF/bluetoothmenu.sh" <<'EOF'
#!/bin/sh
on=$(bluetoothctl show 2>/dev/null | sed -n 's/.*Powered: \([a-z]*\).*/\1/p')
[ "$on" = "yes" ] && t="Выключить Bluetooth" || t="Включить Bluetooth"
{
    echo "$t"
    bluetoothctl devices Connected 2>/dev/null | while read -r _ mac name; do echo "disconnect $mac $name"; done
    bluetoothctl devices Paired 2>/dev/null    | while read -r _ mac name; do echo "connect $mac $name"; done
} | wmenu -p "Bluetooth:" | {
    read -r act mac rest
    case "$act" in
        Включить)    bluetoothctl power on ;;
        Выключить)   bluetoothctl power off ;;
        connect)     [ -n "$mac" ] && bluetoothctl connect "$mac" ;;
        disconnect)  [ -n "$mac" ] && bluetoothctl disconnect "$mac" ;;
    esac
}
EOF

# ---------------------------------------------------------------- volmenu.sh
cat > "$CONF/volmenu.sh" <<'EOF'
#!/bin/sh
cur=$(wpctl get_volume @DEFAULT_AUDIO_SINK@ 2>/dev/null | awk '{printf "%d", int($2*100+0.5)}')
choice=$(printf '%s\n' \
    "Громче (+10%)" \
    "Тише (-10%)" \
    "Mute вкл/выкл" \
    "Текущая громкость: ${cur:-?}% (просто посмотреть)" | wmenu -p "Звук:")
case "$choice" in
    "Громче (+10%)") wpctl set-volume @DEFAULT_AUDIO_SINK@ 10%+ ;;
    "Тише (-10%)")   wpctl set-volume @DEFAULT_AUDIO_SINK@ 10%- ;;
    "Mute вкл/выкл") wpctl set-volume @DEFAULT_AUDIO_SINK@ toggle ;;
esac
EOF

# ---------------------------------------------------------------- taskmenu.sh
cat > "$CONF/taskmenu.sh" <<'EOF'
#!/bin/sh
swaymsg -t get_windows -r | sed 's/},{/}\n{/g' | while IFS= read -r chunk; do
    id=$(printf '%s' "$chunk" | grep -o '"id":[0-9]*' | head -n1 | cut -d: -f2)
    name=$(printf '%s' "$chunk" | grep -o '"name":"[^"]*"' | head -n1 | sed 's/^"name":"//; s/"$//')
    [ -n "$id" ] && [ -n "$name" ] && echo "$id|$name"
done | wmenu -p "Запущенные окна (клик = перейти):" | {
    read -r sel
    id=${sel%%|*}
    [ -n "$id" ] && swaymsg "[con_id=$id] focus"
}
EOF

# ---------------------------------------------------------------- i3status.conf
cat > "$CONF/i3status.conf" <<'EOF'
general {
    output_format = "i3bar"
    interval = 2
    colors = true
}
order += "cpu_usage"
order += "load"
order += "memory"
order += "disk /"
order += "tztime local" {
    format = "%a %d.%m %H:%M"
}
EOF

# ---------------------------------------------------------------- патч sway config
# 1) status bar вместо голого i3status — наш bar.sh
if ! grep -q "status_command $CONF/bar.sh" "$CONF/config"; then
    if grep -q 'status_command i3status' "$CONF/config"; then
        sed -i "s|status_command i3status|status_command $CONF/bar.sh|" "$CONF/config"
    else
        cat >> "$CONF/config" <<EOF

bar {
    status_command $CONF/bar.sh
    position top
}
EOF
    fi
fi
# 2) хоткеи для меню
if ! grep -q 'powermenu.sh' "$CONF/config"; then
    cat >> "$CONF/config" <<EOF

# --- Меню из status bar / хоткеи ---
bindsym \$mod+F1 exec $CONF/hotkeys.sh
bindsym \$mod+Shift+p exec $CONF/powermenu.sh
bindsym \$mod+b exec $CONF/bluetoothmenu.sh
bindsym \$mod+Shift+v exec $CONF/volmenu.sh
EOF
fi

chmod +x "$CONF"/*.sh
chown -R "$USER_NAME:$USER_NAME" "$UHOME"
echo "Готово. В sway выполни перезагрузку конфига: \$mod+Shift+c"
