#!/usr/bin/env bash
set -uo pipefail

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
PROJECT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
PROJECT_OWNER="$(stat -c '%U' "$PROJECT_DIR" 2>/dev/null || true)"
[[ -n "$PROJECT_OWNER" && "$PROJECT_OWNER" != "UNKNOWN" ]] || PROJECT_OWNER=root
MENU_DIR="$PROJECT_DIR/.zapret-menu"
CONFIG="$PROJECT_DIR/config"
CONFIG_DEFAULT="$PROJECT_DIR/config.default"
GENERATED="$MENU_DIR/generated.conf"
SETTINGS="$MENU_DIR/settings.conf"
ROUTES="$MENU_DIR/routes.tsv"
STRATEGIES="$MENU_DIR/strategies.tsv"
CANDIDATES="$MENU_DIR/candidates.tsv"
BASE_OPT_FILE="$MENU_DIR/base_nfqws_opt"
BLACKLIST="$MENU_DIR/blacklist.txt"
BLACKLIST_ACTIVE="$MENU_DIR/blacklist.active.txt"
GROUPS_FILE="$MENU_DIR/groups.tsv"
GROUPS_DIR="$MENU_DIR/groups"
GROUPS_SRC_DIR="$PROJECT_DIR/groups"
GROUPS_ORDER="$MENU_DIR/groups-order.txt"
LISTS_DIR="$MENU_DIR/lists"
BACKUP_DIR="$MENU_DIR/backups"
LOG_DIR="$MENU_DIR/logs"
CACHE_DIR="$MENU_DIR/strategies-cache"
UNIT_DIR="$MENU_DIR/systemd"
UNIT_FILE="$UNIT_DIR/zapret-adaptive-linux.service"
AUTO_SERVICE="zapret-autotune.service"
AUTO_TIMER="zapret-autotune.timer"
AUTO_SERVICE_FILE="$UNIT_DIR/$AUTO_SERVICE"
AUTO_TIMER_FILE="$UNIT_DIR/$AUTO_TIMER"
DIAG_FILE="$MENU_DIR/diagnostics.tsv"
DIAG_FAILED="$MENU_DIR/diagnostics-failed.txt"
DIAG_META="$MENU_DIR/diagnostics.meta"
SERVICE_NAME="zapret-adaptive-linux"
SERVICE_UNIT="${SERVICE_NAME}.service"
ORIGINAL_SERVICE="zapret.service"
OTHER_ZAPRET_SERVICES="zapret2.service zapret_discord_youtube.service"
INIT_SCRIPT="$PROJECT_DIR/init.d/sysv/zapret"
BLOCKCHECK="$PROJECT_DIR/blockcheck.sh"
FLOWSEAL_DIR="$CACHE_DIR/flowseal"
CUSTOM_DIR="$CACHE_DIR/custom"
NFQWS=""
SYSTEMD_OK=0
AUTOTUNE_ACTIVE=0
AUTOTUNE_GENERATED_EXISTED=0
AUTOTUNE_ORIGINAL_ACTIVE=0
AUTOTUNE_ASSUME_YES=0
TEST_ACTIVE=0
SUDO_REEXEC="${ZAPRET_MENU_REEXEC:-0}"

if [[ -t 1 ]]; then
    C_RED=$'\033[31m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_BLUE=$'\033[34m'
    C_CYAN=$'\033[36m'
    C_BOLD=$'\033[1m'
    C_DIM=$'\033[2m'
    C_RESET=$'\033[0m'
else
    C_RED=""
    C_GREEN=""
    C_YELLOW=""
    C_BLUE=""
    C_CYAN=""
    C_BOLD=""
    C_DIM=""
    C_RESET=""
fi

log() { printf '%s\n' "$*"; }
info() { printf '%s%s%s\n' "$C_BLUE" "$*" "$C_RESET"; }
ok() { printf '%s%s%s\n' "$C_GREEN" "$*" "$C_RESET"; }
warn() { printf '%s%s%s\n' "$C_YELLOW" "$*" "$C_RESET" >&2; }
err() { printf '%s%s%s\n' "$C_RED" "$*" "$C_RESET" >&2; }
die() { err "$*"; exit 1; }

usage() {
    cat <<'EOF'
zapret-menu.sh - адаптивное меню zapret для Linux

Использование:
  ./zapret-menu.sh                  интерактивное меню
  ./zapret-menu.sh status           показать статус и маршруты
  ./zapret-menu.sh routes           показать маршруты
  ./zapret-menu.sh autotune [домены...]
  ./zapret-menu.sh diagnose         проверить домены без zapret и с zapret
  ./zapret-menu.sh autotune-auto    один запуск авто-перебора (для таймера)
  ./zapret-menu.sh apply            собрать и применить конфигурацию
  ./zapret-menu.sh update           обновить проект из форка
  ./zapret-menu.sh deps             скачать стратегии и проверить nfqws
  ./zapret-menu.sh service status
  ./zapret-menu.sh service start|stop|restart
  ./zapret-menu.sh --help

Все данные хранятся в папке проекта:
  <папка проекта>/.zapret-menu/

Требуется Linux и root. Windows не поддерживается.
EOF
}

pause() {
    [[ -t 0 ]] || return 0
    printf '\n%sНажмите Enter для продолжения...%s' "$C_DIM" "$C_RESET"
    read -r _
}

# Один ключ без Enter. Если ввод не с терминала — читаем строку.
choose() {
    local key="" junk=""
    printf '%sВыбор:%s ' "$C_BOLD" "$C_RESET"
    if [[ -t 0 ]]; then
        IFS= read -rsn1 key || true
        # стрелки и прочие escape-последовательности не должны попадать в меню
        if [[ "$key" == $'\033' ]]; then
            IFS= read -rsn2 -t 0.02 junk || true
            key=""
        fi
        printf '%s\n' "$key"
    else
        IFS= read -r key || true
    fi
    REPLY="${key:-}"
}

menu_title() {
    printf '%s%s%s\n' "$C_BOLD$C_CYAN" " $1" "$C_RESET"
    printf '%s\n' "──────────────────────────────────────────────────────────────"
}

menu_section() { printf '\n %s%s%s\n' "$C_DIM" "$1" "$C_RESET"; }
menu_item() { printf '   %s[%s]%s %s\n' "$C_CYAN" "$1" "$C_RESET" "$2"; }
menu_back() {
    if [[ "${1:-}" == "exit" ]]; then
        printf '\n   %s[0]%s Выход\n' "$C_CYAN" "$C_RESET"
    else
        printf '\n   %s[0]%s Назад\n' "$C_CYAN" "$C_RESET"
    fi
}
onoff() { [[ "${1:-0}" == "1" ]] && printf 'вкл' || printf 'выкл'; }

confirm() {
    local prompt="$1" def="${2:-N}" answer
    if [[ "$def" == "Y" ]]; then
        printf '%s [Y/n]: ' "$prompt"
    else
        printf '%s [y/N]: ' "$prompt"
    fi
    read -r answer
    answer="${answer:-$def}"
    [[ "$answer" =~ ^[YyДд]$ ]]
}

require_root() {
    [[ $EUID -eq 0 ]] && return 0
    if [[ "$SUDO_REEXEC" == "1" ]]; then
        die "Не удалось получить root через sudo"
    fi
    command -v sudo >/dev/null 2>&1 || die "Нужен root. Установите sudo или запустите от root."
    export ZAPRET_MENU_REEXEC=1
    exec sudo -E bash "$SCRIPT_PATH" "$@"
}

cleanup_owner() {
    if [[ -n "${SUDO_UID:-}" && "${SUDO_UID:-0}" != "0" && -d "$MENU_DIR" ]]; then
        chown -R "$SUDO_UID:${SUDO_GID:-$SUDO_UID}" "$MENU_DIR" 2>/dev/null || true
    fi
}

restore_pre_autotune() {
    if [[ -f "$GENERATED.pre-autotune" ]]; then
        mv -f "$GENERATED.pre-autotune" "$GENERATED" 2>/dev/null || true
    elif [[ "$AUTOTUNE_GENERATED_EXISTED" != "1" ]]; then
        rm -f "$GENERATED"
    fi
}

restore_original_after_autotune() {
    if [[ "$AUTOTUNE_ORIGINAL_ACTIVE" == "1" ]]; then
        original_start >/dev/null 2>&1 || true
        AUTOTUNE_ORIGINAL_ACTIVE=0
    fi
}

cleanup() {
    if [[ "$AUTOTUNE_ACTIVE" == "1" ]]; then
        stop_our_service quiet || true
        restore_pre_autotune
        restore_original_after_autotune
    fi
    cleanup_owner
}

trap cleanup EXIT
trap 'exit 130' INT TERM

ensure_layout() {
    local groups_new=0
    if [[ "$PROJECT_DIR" == *[[:space:]]* ]]; then
        die "Путь проекта содержит пробелы. Перенесите проект в путь без пробелов."
    fi
    mkdir -p "$MENU_DIR" "$GROUPS_DIR" "$LISTS_DIR" "$BACKUP_DIR" "$LOG_DIR" "$CACHE_DIR" "$UNIT_DIR"
    if [[ ! -f "$CONFIG" ]]; then
        [[ -f "$CONFIG_DEFAULT" ]] || die "Не найден config.default"
        cp -f "$CONFIG_DEFAULT" "$CONFIG"
    fi
    if [[ ! -f "$SETTINGS" ]]; then
        cat >"$SETTINGS" <<'EOF'
TEST_TIMEOUT=8
TEST_RETRIES=1
MAX_NORMAL_CANDIDATES=60
CHECK_IPV4=1
CHECK_IPV6=0
CHECK_QUIC=0
AUTO_RESTART=1
FLOWSEAL_REPO="Flowseal/zapret-discord-youtube"
FLOWSEAL_REF="main"
CUSTOM_REPO="Sergeydigl3/zapret-discord-youtube-linux"
CUSTOM_REF="master"
AUTO_ZAPRET_SCHEDULE="off"
AUTO_ZAPRET_DOMAINS="failed"
AUTO_ZAPRET_MODE="full"
AUTO_ZAPRET_THRESHOLD=50
EOF
    fi
    if [[ ! -f "$ROUTES" ]]; then
        printf '#domain\tstrategy_id\tstate\tupdated\n' >"$ROUTES"
    fi
    if [[ ! -f "$STRATEGIES" ]]; then
        printf '#id\tlabel\ttcp_args\tudp_args\tsource\ttested_at\n' >"$STRATEGIES"
    fi
    if [[ ! -f "$GROUPS_FILE" ]]; then
        printf '#id\tname\tmode\tenabled\tapplied\tstrategy\tupdated\n' >"$GROUPS_FILE"
        groups_new=1
    fi
    [[ "$groups_new" == "1" ]] && seed_groups
    : >>"$GROUPS_ORDER"
    : >>"$BLACKLIST"
    chmod +x "$INIT_SCRIPT" "$BLOCKCHECK" 2>/dev/null || true
}

acquire_lock() {
    command -v flock >/dev/null 2>&1 || return 0
    exec 9>"$MENU_DIR/lock"
    flock -n 9 || die "Меню уже запущено в другом экземпляре"
}

load_settings() {
    [[ -f "$SETTINGS" ]] && . "$SETTINGS"
    : "${TEST_TIMEOUT:=8}"
    : "${TEST_RETRIES:=1}"
    : "${MAX_NORMAL_CANDIDATES:=60}"
    : "${CHECK_IPV4:=1}"
    : "${CHECK_IPV6:=0}"
    : "${CHECK_QUIC:=0}"
    : "${AUTO_RESTART:=1}"
    : "${FLOWSEAL_REPO:=Flowseal/zapret-discord-youtube}"
    : "${FLOWSEAL_REF:=main}"
    : "${CUSTOM_REPO:=Sergeydigl3/zapret-discord-youtube-linux}"
    : "${CUSTOM_REF:=master}"
    : "${AUTO_ZAPRET_SCHEDULE:=off}"
    : "${AUTO_ZAPRET_DOMAINS:=failed}"
    : "${AUTO_ZAPRET_MODE:=full}"
    : "${AUTO_ZAPRET_THRESHOLD:=50}"
}

save_settings() {
    {
        printf 'TEST_TIMEOUT=%q\n' "$TEST_TIMEOUT"
        printf 'TEST_RETRIES=%q\n' "$TEST_RETRIES"
        printf 'MAX_NORMAL_CANDIDATES=%q\n' "$MAX_NORMAL_CANDIDATES"
        printf 'CHECK_IPV4=%q\n' "$CHECK_IPV4"
        printf 'CHECK_IPV6=%q\n' "$CHECK_IPV6"
        printf 'CHECK_QUIC=%q\n' "$CHECK_QUIC"
        printf 'AUTO_RESTART=%q\n' "$AUTO_RESTART"
        printf 'FLOWSEAL_REPO=%q\n' "$FLOWSEAL_REPO"
        printf 'FLOWSEAL_REF=%q\n' "$FLOWSEAL_REF"
        printf 'CUSTOM_REPO=%q\n' "$CUSTOM_REPO"
        printf 'CUSTOM_REF=%q\n' "$CUSTOM_REF"
        printf 'AUTO_ZAPRET_SCHEDULE=%q\n' "$AUTO_ZAPRET_SCHEDULE"
        printf 'AUTO_ZAPRET_DOMAINS=%q\n' "$AUTO_ZAPRET_DOMAINS"
        printf 'AUTO_ZAPRET_MODE=%q\n' "$AUTO_ZAPRET_MODE"
        printf 'AUTO_ZAPRET_THRESHOLD=%q\n' "$AUTO_ZAPRET_THRESHOLD"
    } >"$SETTINGS"
}

detect_nfqws() {
    if [[ -x "$PROJECT_DIR/binaries/my/nfqws" ]]; then
        NFQWS="$PROJECT_DIR/binaries/my/nfqws"
    elif [[ -x "$PROJECT_DIR/nfq/nfqws" ]]; then
        NFQWS="$PROJECT_DIR/nfq/nfqws"
    elif command -v nfqws >/dev/null 2>&1; then
        NFQWS="$(command -v nfqws)"
    else
        NFQWS=""
    fi
}

require_nfqws() {
    detect_nfqws
    if [[ -z "$NFQWS" ]]; then
        err "nfqws не найден."
        err "Соберите его: make -C \"$PROJECT_DIR\" systemd"
        return 1
    fi
    return 0
}

is_systemd() {
    [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1
}

unit_installed() {
    [[ -e "/etc/systemd/system/$SERVICE_UNIT" || -L "/etc/systemd/system/$SERVICE_UNIT" ]]
}

service_active() {
    local name="$1"
    is_systemd || return 1
    systemctl is-active --quiet "$name"
}

service_enabled() {
    local name="$1"
    is_systemd || return 1
    systemctl is-enabled --quiet "$name" >/dev/null 2>&1
}

our_pids() {
    local p exe
    for p in /var/run/nfqws*.pid; do
        [[ -f "$p" ]] || continue
        read -r p <"$p" 2>/dev/null || continue
        [[ -d "/proc/$p" ]] || continue
        exe="$(readlink -f "/proc/$p/exe" 2>/dev/null || true)"
        [[ "$exe" == "$PROJECT_DIR"/* ]] && printf '%s\n' "$p"
    done
}

our_service_active() {
    if unit_installed && is_systemd; then
        systemctl is-active --quiet "$SERVICE_UNIT" && return 0
    fi
    [[ -n "$(our_pids)" ]]
}

original_active() {
    service_active "$ORIGINAL_SERVICE"
}

other_zapret_services_active() {
    local name
    for name in $OTHER_ZAPRET_SERVICES; do
        [[ "$name" == "$ORIGINAL_SERVICE" ]] && continue
        service_active "$name" && printf '%s\n' "$name"
    done
}

start_our_service() {
    local quiet="${1:-}" foreign
    if original_active; then
        err "Оригинальный $ORIGINAL_SERVICE активен. Остановите его вручную:"
        err "  systemctl stop $ORIGINAL_SERVICE && systemctl disable $ORIGINAL_SERVICE"
        return 1
    fi
    foreign="$(other_zapret_services_active)"
    if [[ -n "$foreign" ]]; then
        foreign="${foreign//$'\n'/ }"
        err "Активны другие сервисы zapret: $foreign"
        err "Остановите их вручную. Автоотключение чужих сервисов не выполняется."
        return 1
    fi
    if unit_installed && is_systemd; then
        [[ "$quiet" == quiet ]] || info "Запуск $SERVICE_UNIT..."
        systemctl start "$SERVICE_UNIT"
        return $?
    fi
    [[ "$quiet" == quiet ]] || info "Запуск через $INIT_SCRIPT..."
    WS_USER="$PROJECT_OWNER" "$INIT_SCRIPT" start
}

stop_our_service() {
    local quiet="${1:-}"
    if unit_installed && is_systemd; then
        [[ "$quiet" == quiet ]] || info "Остановка $SERVICE_UNIT..."
        systemctl stop "$SERVICE_UNIT" >/dev/null 2>&1 || true
        return 0
    fi
    [[ "$quiet" == quiet ]] || info "Остановка через $INIT_SCRIPT..."
    "$INIT_SCRIPT" stop >/dev/null 2>&1 || true
    return 0
}

restart_our_service() {
    stop_our_service quiet || true
    sleep 1
    start_our_service quiet
    sleep 1
    our_service_active
}

original_stop() {
    if original_active; then
        info "Остановка оригинального $ORIGINAL_SERVICE..."
        systemctl stop "$ORIGINAL_SERVICE" || return 1
        sleep 1
    fi
    return 0
}

original_start() {
    if ! is_systemd; then
        err "systemd не обнаружен"
        return 1
    fi
    systemctl start "$ORIGINAL_SERVICE"
}

original_disable() {
    is_systemd || return 1
    systemctl disable "$ORIGINAL_SERVICE" >/dev/null 2>&1 || true
}

write_unit_file() {
    mkdir -p "$UNIT_DIR"
    cat >"$UNIT_FILE" <<EOF
[Unit]
Description=zapret adaptive linux
Documentation=file://$PROJECT_DIR/zapret-menu.sh
After=network-online.target
Wants=network-online.target
Conflicts=$ORIGINAL_SERVICE

[Service]
Type=forking
Environment=WS_USER=$PROJECT_OWNER
ExecStart=/bin/sh -c 'exec "$INIT_SCRIPT" start'
ExecStop=/bin/sh -c 'exec "$INIT_SCRIPT" stop'
TimeoutSec=30
IgnoreSIGPIPE=no
GuessMainPID=no
RemainAfterExit=no

[Install]
WantedBy=multi-user.target
EOF
    chmod 644 "$UNIT_FILE"
}

register_unit() {
    is_systemd || { err "systemd не обнаружен"; return 1; }
    write_unit_file
    ln -sfn "$UNIT_FILE" "/etc/systemd/system/$SERVICE_UNIT"
    systemctl daemon-reload
}

enable_unit() {
    is_systemd || return 1
    if ! systemctl enable "$SERVICE_UNIT" >/dev/null 2>&1; then
        mkdir -p /etc/systemd/system/multi-user.target.wants
        ln -sfn "/etc/systemd/system/$SERVICE_UNIT" "/etc/systemd/system/multi-user.target.wants/$SERVICE_UNIT"
        systemctl daemon-reload
    fi
}

disable_unit() {
    is_systemd || return 1
    systemctl disable "$SERVICE_UNIT" >/dev/null 2>&1 || true
    rm -f "/etc/systemd/system/multi-user.target.wants/$SERVICE_UNIT"
    systemctl daemon-reload >/dev/null 2>&1 || true
}

unregister_unit() {
    stop_our_service quiet || true
    disable_unit || true
    rm -f "/etc/systemd/system/$SERVICE_UNIT"
    if is_systemd; then
        systemctl daemon-reload
    fi
}

install_unit_only() {
    is_systemd || { err "systemd не обнаружен"; return 1; }
    register_unit || return 1
    ok "Юнит зарегистрирован: /etc/systemd/system/$SERVICE_UNIT -> $UNIT_FILE"
}

config_value() {
    local key="$1"
    (
        cd "$PROJECT_DIR" || exit 1
        export ZAPRET_MENU_SKIP_INCLUDE=1
        . ./config >/dev/null 2>&1 || true
        eval "printf '%s' \"\${$key:-}\""
    )
}

ensure_config_include() {
    if grep -Fq "# >>> zapret-menu managed >>>" "$CONFIG" 2>/dev/null; then
        return 0
    fi
    cp -a "$CONFIG" "$BACKUP_DIR/config-$(date +%Y%m%d-%H%M%S)"
    {
        printf '\n# >>> zapret-menu managed >>>\n'
        printf '[ -n "${ZAPRET_MENU_SKIP_INCLUDE:-}" ] || [ ! -r "%s" ] || . "%s"\n' "$GENERATED" "$GENERATED"
        printf '# <<< zapret-menu managed <<<\n'
    } >>"$CONFIG"
}

remove_config_include() {
    local tmp="$CONFIG.tmp.$$"
    awk '
        /^# >>> zapret-menu managed >>>$/ {skip=1; next}
        /^# <<< zapret-menu managed <<<$/ {skip=0; next}
        skip != 1 {print}
    ' "$CONFIG" >"$tmp"
    mv -f "$tmp" "$CONFIG"
}

capture_base_opt() {
    if [[ ! -f "$BASE_OPT_FILE" ]]; then
        config_value NFQWS_OPT >"$BASE_OPT_FILE"
    fi
}

reset_base_opt() {
    config_value NFQWS_OPT >"$BASE_OPT_FILE"
    ok "Базовый NFQWS_OPT перечитан из config"
}

backup_config() {
    cp -a "$CONFIG" "$BACKUP_DIR/config-$(date +%Y%m%d-%H%M%S)"
}

backup_state() {
    local ts
    ts="$(date +%Y%m%d-%H%M%S)"
    tar -czf "$BACKUP_DIR/state-$ts.tar.gz" -C "$MENU_DIR" \
        routes.tsv strategies.tsv settings.conf blacklist.txt groups.tsv groups lists generated.conf 2>/dev/null || true
    cp -a "$CONFIG" "$BACKUP_DIR/config-$ts" 2>/dev/null || true
}

normalize_domain() {
    local d="$1"
    d="${d,,}"
    d="${d#"${d%%[![:space:]]*}"}"
    d="${d%"${d##*[![:space:]]}"}"
    [[ "$d" != *[[:space:]]* ]] || return 1
    d="${d#http://}"
    d="${d#https://}"
    d="${d%%/*}"
    d="${d%%\?*}"
    d="${d%%#*}"
    d="${d%.}"
    if [[ "$d" == *:* ]]; then
        d="${d%%:*}"
    fi
    [[ -n "$d" ]] || return 1
    local core="${d#^}"
    [[ "$core" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || return 1
    [[ "$core" == *..* ]] && return 1
    printf '%s' "$d"
}

sanitize_domains_to_file() {
    local src="$1" dst="$2" raw d count=0
    : >"$dst"
    while IFS= read -r raw || [[ -n "$raw" ]]; do
        raw="${raw%%#*}"
        raw="${raw%$'\r'}"
        [[ -z "${raw//[[:space:]]/}" ]] && continue
        if d="$(normalize_domain "$raw")"; then
            printf '%s\n' "$d" >>"$dst"
            count=$((count + 1))
        fi
    done <"$src"
    sort -u "$dst" -o "$dst"
    printf '%s' "$count"
}

edit_file() {
    local file="$1" editor="${EDITOR:-}"
    if [[ -z "$editor" ]]; then
        for e in nano vim vi; do
            if command -v "$e" >/dev/null 2>&1; then
                editor="$e"
                break
            fi
        done
    fi
    [[ -n "$editor" ]] || { err "Не найден редактор. Задайте EDITOR."; return 1; }
    if [[ -n "${SUDO_USER:-}" && "${SUDO_USER:-}" != "root" && -n "${SUDO_UID:-}" ]]; then
        chown "$SUDO_UID:${SUDO_GID:-$SUDO_UID}" "$file" 2>/dev/null || true
        sudo -u "$SUDO_USER" env EDITOR="$editor" sh -c '"$EDITOR" "$1"' _ "$file"
    else
        $editor "$file"
    fi
}

strategy_ids() {
    awk -F '\t' '!/^#/ && NF >= 1 && $1 != "" {print $1}' "$STRATEGIES" | sort -u
}

strategy_field() {
    local id="$1" field="$2"
    awk -F '\t' -v id="$id" -v f="$field" '!/^#/ && $1 == id {print $f; exit}' "$STRATEGIES"
}

strategy_by_args() {
    local tcp="$1" udp="$2"
    awk -F '\t' -v t="$tcp" -v u="$udp" '!/^#/ && $3 == t && $4 == u {print $1; exit}' "$STRATEGIES"
}

new_strategy_id() {
    local tcp="$1" udp="$2" sum
    if command -v sha1sum >/dev/null 2>&1; then
        sum="$(printf '%s\n%s\n' "$tcp" "$udp" | sha1sum | cut -c1-12)"
    else
        sum="$(date +%s%N)"
    fi
    printf 's%s' "$sum"
}

add_strategy() {
    local label="$1" tcp="$2" udp="$3" source="$4" id
    id="$(strategy_by_args "$tcp" "$udp")"
    if [[ -n "$id" ]]; then
        printf '%s' "$id"
        return 0
    fi
    id="$(new_strategy_id "$tcp" "$udp")"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$label" "$tcp" "$udp" "$source" "$(date +%Y-%m-%dT%H:%M:%S)" >>"$STRATEGIES"
    printf '%s' "$id"
}

save_route() {
    local domain="$1" id="$2" state="${3:-active}" tmp="$ROUTES.tmp.$$"
    awk -F '\t' -v d="$domain" '/^#/ || $1 != d' "$ROUTES" >"$tmp"
    printf '%s\t%s\t%s\t%s\n' "$domain" "$id" "$state" "$(date +%Y-%m-%dT%H:%M:%S)" >>"$tmp"
    mv -f "$tmp" "$ROUTES"
}

delete_route() {
    local domain="$1" tmp="$ROUTES.tmp.$$"
    awk -F '\t' -v d="$domain" '/^#/ || $1 != d' "$ROUTES" >"$tmp"
    mv -f "$tmp" "$ROUTES"
}

route_strategy() {
    local domain="$1"
    awk -F '\t' -v d="$domain" '!/^#/ && $1 == d {print $2; exit}' "$ROUTES"
}

route_count() {
    awk '!/^#/ && NF >= 2 && $3 != "disabled"' "$ROUTES" | wc -l | tr -d ' '
}

route_domains() {
    awk -F '\t' '!/^#/ && NF >= 2 && $1 != "" && $3 != "disabled" {print $1}' "$ROUTES" | sort -u
}

route_updated() {
    awk -F '\t' -v d="$1" '!/^#/ && $1 == d {print $4; exit}' "$ROUTES"
}

set_route_state() {
    local domain="$1" state="$2" tmp="$ROUTES.tmp.$$"
    awk -F '\t' -v d="$domain" -v s="$state" 'BEGIN{OFS="\t"} /^#/ {print; next} $1 == d {$3 = s} {print}' "$ROUTES" >"$tmp"
    mv -f "$tmp" "$ROUTES"
}

strategy_domains() {
    local id="$1"
    awk -F '\t' -v id="$id" '!/^#/ && $2 == id && $3 != "disabled" {print $1}' "$ROUTES" | sort -u
}

# ---------------------------------------------------------------- именованные списки

group_ids() {
    awk -F '\t' '!/^#/ && $1 != "" {print $1}' "$GROUPS_FILE"
}

group_field() {
    local id="$1" f="$2"
    awk -F '\t' -v id="$id" -v f="$f" '!/^#/ && $1 == id {print $f; exit}' "$GROUPS_FILE"
}

group_file() {
    printf '%s/%s.txt' "$GROUPS_DIR" "$1"
}

group_domains() {
    local f
    f="$(group_file "$1")"
    [[ -s "$f" ]] || return 0
    sanitize_domains_to_file "$f" "$f.norm.$$" >/dev/null 2>&1 || true
    [[ -f "$f.norm.$$" ]] && mv -f "$f.norm.$$" "$f"
    cat "$f"
}

group_count() {
    group_domains "$1" | wc -l | tr -d ' '
}

group_ids_by_index() {
    local want="$1" i=0 id
    while IFS=$'\t' read -r id _; do
        [[ "$id" == \#* || -z "$id" ]] && continue
        i=$((i + 1))
        if [[ "$i" == "$want" ]]; then
            printf '%s' "$id"
            return 0
        fi
    done <"$GROUPS_FILE"
    return 1
}

group_set() {
    local id="$1" f="$2" value="$3" tmp="$GROUPS_FILE.tmp.$$"
    awk -F '\t' -v id="$id" -v f="$f" -v v="$value" 'BEGIN{OFS="\t"} /^#/ {print; next} $1 == id {$f = v} {print}' "$GROUPS_FILE" >"$tmp"
    mv -f "$tmp" "$GROUPS_FILE"
}

group_slug() {
    local s="${1,,}" base
    s="${s// /-}"
    s="$(printf '%s' "$s" | tr -cd 'a-z0-9._-')"
    [[ -n "$s" ]] || s="group"
    base="$s"
    local n=2
    while [[ -n "$(group_field "$s" 1)" ]]; do
        s="$base-$n"
        n=$((n + 1))
    done
    printf '%s' "$s"
}

seed_groups() {
    local defaults="$GROUPS_SRC_DIR/defaults.tsv" id name mode enabled src
    [[ -f "$defaults" ]] || return 0
    while IFS=$'\t' read -r id name mode enabled; do
        [[ "$id" == \#* || -z "$id" ]] && continue
        src="$GROUPS_SRC_DIR/$id.txt"
        [[ -f "$src" ]] || continue
        sanitize_domains_to_file "$src" "$GROUPS_DIR/$id.txt" >/dev/null 2>&1 || continue
        printf '%s\t%s\t%s\t%s\t0\t-\t%s\n' "$id" "$name" "$mode" "${enabled:-0}" \
            "$(date '+%Y-%m-%dT%H:%M:%S')" >>"$GROUPS_FILE"
    done <"$defaults"
}

ensure_group_order() {
    local id
    local -a current=() valid=()
    local -A seen=()
    [[ -f "$GROUPS_ORDER" ]] && mapfile -t current <"$GROUPS_ORDER"
    for id in "${current[@]}"; do
        [[ -n "$id" && -n "$(group_field "$id" 1)" ]] || continue
        [[ "$(group_field "$id" 3)" == "bypass" ]] || continue
        [[ -n "${seen[$id]:-}" ]] && continue
        seen[$id]=1
        valid+=("$id")
    done
    for id in $(group_ids); do
        [[ "$(group_field "$id" 3)" == "bypass" ]] || continue
        [[ -n "${seen[$id]:-}" ]] && continue
        seen[$id]=1
        valid+=("$id")
    done
    if [[ ${#valid[@]} -gt 0 ]]; then
        printf '%s\n' "${valid[@]}" >"$GROUPS_ORDER"
    else
        : >"$GROUPS_ORDER"
    fi
}

ordered_bypass_groups() {
    local id
    ensure_group_order
    while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        [[ "$(group_field "$id" 3)" == "bypass" ]] && printf '%s\n' "$id"
    done <"$GROUPS_ORDER"
}

ordered_group_ids_all() {
    local id
    ordered_bypass_groups
    for id in $(group_ids); do
        [[ "$(group_field "$id" 3)" == "exclude" ]] && printf '%s\n' "$id"
    done
}

group_order_move() {
    local from="$1" to="$2" id i pos
    local -a ids=() rest=() out=()
    mapfile -t ids < <(ordered_bypass_groups)
    [[ ${#ids[@]} -gt 0 ]] || { err "Нет списков обхода"; return 1; }
    [[ "$from" =~ ^[0-9]+$ && "$to" =~ ^[0-9]+$ ]] || { err "Нужны два номера"; return 1; }
    [[ "$from" -ge 1 && "$from" -le ${#ids[@]} ]] || { err "Номер списка вне диапазона"; return 1; }
    [[ "$to" -ge 1 && "$to" -le ${#ids[@]} ]] || { err "Новое место вне диапазона"; return 1; }
    id="${ids[$((from - 1))]}"
    for ((i = 0; i < ${#ids[@]}; i++)); do
        [[ "$i" -eq "$((from - 1))" ]] && continue
        rest+=("${ids[$i]}")
    done
    pos=$((to - 1))
    [[ "$pos" -gt ${#rest[@]} ]] && pos=${#rest[@]}
    for ((i = 0; i < pos; i++)); do
        out+=("${rest[$i]}")
    done
    out+=("$id")
    for ((i = pos; i < ${#rest[@]}; i++)); do
        out+=("${rest[$i]}")
    done
    printf '%s\n' "${out[@]}" >"$GROUPS_ORDER"
    return 0
}

sync_groups() {
    local id name mode enabled applied strategy updated d
    local -A group_domain=()
    local -A bp_active=()
    local -A bp_strategy=()
    while IFS=$'\t' read -r id name mode enabled applied strategy updated; do
        [[ "$id" == \#* || -z "$id" ]] && continue
        [[ "$mode" == "bypass" && "$applied" == "1" ]] || continue
        while IFS= read -r d; do
            [[ -n "$d" ]] || continue
            group_domain[$d]=1
            if [[ "$enabled" == "1" ]]; then
                bp_active[$d]=1
                if [[ -n "$strategy" && "$strategy" != "-" && -n "$(strategy_field "$strategy" 1)" ]]; then
                    bp_strategy[$d]="$strategy"
                fi
            fi
        done < <(group_domains "$id")
    done <"$GROUPS_FILE"
    for d in "${!group_domain[@]}"; do
        if [[ -n "${bp_active[$d]:-}" ]]; then
            if [[ -n "$(route_strategy "$d")" ]]; then
                set_route_state "$d" active
            elif [[ -n "${bp_strategy[$d]:-}" ]]; then
                save_route "$d" "${bp_strategy[$d]}" active
            fi
        elif [[ -n "$(route_strategy "$d")" ]]; then
            set_route_state "$d" disabled
        fi
    done
}

build_blacklist_active() {
    local id name mode enabled applied strategy updated src="$MENU_DIR/.exclude.$$"
    : >"$src"
    [[ -s "$BLACKLIST" ]] && cat "$BLACKLIST" >>"$src"
    while IFS=$'\t' read -r id name mode enabled applied strategy updated; do
        [[ "$id" == \#* || -z "$id" ]] && continue
        [[ "$mode" == "exclude" && "$enabled" == "1" ]] || continue
        cat "$(group_file "$id")" >>"$src" 2>/dev/null || true
    done <"$GROUPS_FILE"
    sanitize_domains_to_file "$src" "$BLACKLIST_ACTIVE" >/dev/null 2>&1 || true
    rm -f "$src"
}

remove_strategy_routes() {
    local id="$1" tmp="$ROUTES.tmp.$$"
    awk -F '\t' -v id="$id" '/^#/ || $2 != id' "$ROUTES" >"$tmp"
    mv -f "$tmp" "$ROUTES"
}

sync_list_files() {
    local id list
    sync_groups
    build_blacklist_active
    for id in $(strategy_ids); do
        list="$LISTS_DIR/$id.txt"
        strategy_domains "$id" >"$list"
        if [[ ! -s "$list" ]]; then
            rm -f "$list"
        fi
    done
}

add_exclude_to_profile() {
    local profile="$1"
    [[ -s "$BLACKLIST_ACTIVE" ]] || { printf '%s' "$profile"; return; }
    if [[ "$profile" == *"--hostlist-exclude="* ]]; then
        printf '%s' "$profile"
    else
        printf '%s --hostlist-exclude=%s' "$profile" "$BLACKLIST_ACTIVE"
    fi
}

split_profiles() {
    local opt="$1" section rest
    rest="$opt"
    while [[ "$rest" == *"--new"* ]]; do
        section="${rest%%--new*}"
        rest="${rest#*--new}"
        if [[ -n "${section//[[:space:]]/}" ]]; then
            printf '%s\n' "$section"
        fi
    done
    if [[ -n "${rest//[[:space:]]/}" ]]; then
        printf '%s\n' "$rest"
    fi
}

find_fake_quic_file() {
    local f
    for f in \
        "$FLOWSEAL_DIR/bin/quic_initial_www_google_com.bin" \
        "$CUSTOM_DIR/bin/quic_initial_www_google_com.bin"
    do
        [[ -r "$f" ]] && { printf '%s' "$f"; return 0; }
    done
    return 1
}

find_fake_discord_file() {
    local f
    for f in \
        "$FLOWSEAL_DIR/bin/ACTIVE_DISCORD_UDP.bin" \
        "$CUSTOM_DIR/bin/ACTIVE_DISCORD_UDP.bin"
    do
        [[ -r "$f" ]] && { printf '%s' "$f"; return 0; }
    done
    return 1
}

discord_voice_profile() {
    local fake
    fake="$(find_fake_discord_file)" || return 1
    printf '%s' "--filter-udp=19294-19344,50000-50100 --filter-l7=discord,stun --dpi-desync=fake --dpi-desync-fake-discord=$fake --dpi-desync-fake-stun=$fake --dpi-desync-repeats=6"
}

generated_udp_ports() {
    local ports range
    ports="$(config_value NFQWS_PORTS_UDP)"
    : "${ports:=443}"
    find_fake_discord_file >/dev/null || { printf '%s' "$ports"; return 0; }
    for range in 19294-19344 50000-50100; do
        [[ ",$ports," == *",$range,"* ]] || ports+=",$range"
    done
    printf '%s' "$ports"
}

add_fake_quic_to_profile() {
    local profile="$1" ports fake
    [[ "$profile" == *"--filter-udp="* ]] || { printf '%s' "$profile"; return 0; }
    [[ "$profile" == *"--dpi-desync-fake-quic="* ]] && { printf '%s' "$profile"; return 0; }
    [[ "$profile" == *"--dpi-desync=fake"* || "$profile" == *"--dpi-desync=fakeknown"* ]] || {
        printf '%s' "$profile"
        return 0
    }
    ports="${profile#*--filter-udp=}"
    ports="${ports%% *}"
    [[ ",$ports," == *,443,* ]] || { printf '%s' "$profile"; return 0; }
    fake="$(find_fake_quic_file)" || { printf '%s' "$profile"; return 0; }
    printf '%s --dpi-desync-fake-quic=%s' "$profile" "$fake"
}

build_generated_opt() {
    local -a profiles=()
    local id list tcp udp filter profile fallback section voice
    local base_tcp base_udp voice_added=0
    base_tcp="$(config_value NFQWS_PORTS_TCP)"
    base_udp="$(config_value NFQWS_PORTS_UDP)"
    : "${base_tcp:=80,443}"
    : "${base_udp:=443}"
    for id in $(strategy_ids); do
        list="$LISTS_DIR/$id.txt"
        [[ -s "$list" ]] || continue
        tcp="$(strategy_field "$id" 3)"
        udp="$(strategy_field "$id" 4)"
        if [[ -n "$tcp" ]]; then
            filter=""
            [[ "$tcp" == *"--filter-tcp="* ]] || filter="--filter-tcp=$base_tcp"
            profile="$filter --hostlist=$list $tcp"
            [[ -n "$filter" ]] || profile="${profile# }"
            profiles+=("$(add_exclude_to_profile "$profile")")
        fi
        if [[ -n "$udp" ]]; then
            filter=""
            [[ "$udp" == *"--filter-udp="* ]] || filter="--filter-udp=$base_udp"
            profile="$filter --hostlist=$list $udp"
            [[ -n "$filter" ]] || profile="${profile# }"
            profile="$(add_fake_quic_to_profile "$profile")"
            profiles+=("$(add_exclude_to_profile "$profile")")
        fi
    done
    fallback="$(cat "$BASE_OPT_FILE" 2>/dev/null || true)"
    if [[ -n "$fallback" ]]; then
        while IFS= read -r section; do
            [[ -n "${section//[[:space:]]/}" ]] || continue
            profiles+=("$(add_exclude_to_profile "$(add_fake_quic_to_profile "$section")")")
        done < <(split_profiles "$fallback")
    fi
    if voice="$(discord_voice_profile)"; then
        for profile in "${profiles[@]}"; do
            [[ "$profile" == *"--dpi-desync-fake-discord="* ]] && { voice_added=1; break; }
        done
        [[ $voice_added -eq 1 ]] || profiles+=("$(add_exclude_to_profile "$voice")")
    fi
    local out="" i
    for i in "${!profiles[@]}"; do
        [[ $i -gt 0 ]] && out+=$' --new\n'
        out+="${profiles[$i]}"
    done
    printf '%s' "$out"
}

posix_single_quote() {
    printf "'%s'" "${1//\'/\'\\\'\'}"
}

write_generated() {
    local opt="$1" tmp="$GENERATED.tmp.$$"
    {
        printf '# generated by zapret-menu.sh %s\n' "$(date +%Y-%m-%dT%H:%M:%S)"
        printf 'NFQWS_ENABLE=1\n'
        printf 'NFQWS_PORTS_UDP=%s\n' "$(generated_udp_ports)"
        printf 'NFQWS_OPT='
        posix_single_quote "$opt"
        printf '\n'
    } >"$tmp"
    mv -f "$tmp" "$GENERATED"
}

validate_opt() {
    local opt="$1" v out rc
    require_nfqws || return 1
    v="${opt//<HOSTLIST_NOAUTO>/}"
    v="${v//<HOSTLIST>/}"
    [[ -n "${v//[[:space:]]/}" ]] || return 0
    local -a args extra=()
    read -r -a args -d '' <<<"$v" || true
    if [[ "$EUID" -eq 0 ]]; then
        extra=(--uid="$(stat -c '%u:%g' "$PROJECT_DIR" 2>/dev/null || printf '0:0')")
    fi
    out="$(timeout 15 "$NFQWS" --dry-run --qnum=200 "${extra[@]}" "${args[@]}" 2>&1)"
    rc=$?
    if [[ "$rc" -ne 0 ]]; then
        printf '%s\n' "$v" >"$MENU_DIR/generated.rejected.opt"
        warn "nfqws --dry-run завершился с кодом $rc"
        [[ -n "$out" ]] && printf '%s\n' "$out" | tail -n 12 >&2
        warn "Параметры сохранены в $MENU_DIR/generated.rejected.opt"
        return 1
    fi
    return 0
}

apply_managed_config() {
    local opt old_generated="" restart="${1:-auto}"
    ensure_layout
    capture_base_opt
    ensure_config_include
    sync_list_files
    opt="$(build_generated_opt)"
    if ! validate_opt "$opt"; then
        err "nfqws не принял сгенерированные параметры. Конфигурация не применена."
        return 1
    fi
    rm -f "$MENU_DIR/generated.rejected.opt"
    [[ -f "$GENERATED" ]] && old_generated="$(cat "$GENERATED")"
    backup_config
    write_generated "$opt"
    if [[ "$restart" == "auto" ]]; then
        if [[ "$AUTO_RESTART" != "1" ]]; then
            info "Автоперезапуск отключён в настройках."
        elif our_service_active || unit_installed; then
            if ! restart_our_service; then
                err "Сервис не запустился. Возвращаю предыдущий generated.conf."
                if [[ -n "$old_generated" ]]; then
                    printf '%s\n' "$old_generated" >"$GENERATED"
                else
                    rm -f "$GENERATED"
                fi
                restart_our_service quiet || true
                return 1
            fi
        fi
    fi
    return 0
}

show_service_status() {
    local orig_a orig_e our_a our_e foreign
    if is_systemd; then
        systemctl is-active --quiet "$ORIGINAL_SERVICE" && orig_a="active" || orig_a="inactive"
        systemctl is-enabled --quiet "$ORIGINAL_SERVICE" >/dev/null 2>&1 && orig_e="enabled" || orig_e="disabled"
        if unit_installed; then
            systemctl is-active --quiet "$SERVICE_UNIT" && our_a="active" || our_a="inactive"
            systemctl is-enabled --quiet "$SERVICE_UNIT" >/dev/null 2>&1 && our_e="enabled" || our_e="disabled"
        else
            our_a="$(our_service_active && echo active || echo inactive)"
            our_e="not installed"
        fi
    else
        orig_a="unknown"
        orig_e="unknown"
        our_a="$(our_service_active && echo active || echo inactive)"
        our_e="direct"
    fi
    printf '  %-34s %-10s %s\n' "$ORIGINAL_SERVICE" "$orig_a" "$orig_e"
    printf '  %-34s %-10s %s\n' "$SERVICE_UNIT" "$our_a" "$our_e"
    foreign="$(other_zapret_services_active)"
    if [[ -n "$foreign" ]]; then
        foreign="${foreign//$'\n'/ }"
        printf '  %-34s %s\n' "другие активные" "$foreign (не трогаем)"
    fi
}

show_routes_table() {
    local domain id state updated label source tcp udp ta ua
    if [[ "$(route_count)" == "0" ]]; then
        warn "Маршруты ещё не настроены."
        return 0
    fi
    printf '%-30s %-13s %-22s %s\n' "ДОМЕН" "СТРАТЕГИЯ" "ИСТОЧНИК" "АРГУМЕНТЫ"
    printf '%-30s %-13s %-22s %s\n' "------------------------------" "-------------" "----------------------" "----------"
    while IFS=$'\t' read -r domain id state updated; do
        [[ "$domain" == \#* || -z "$domain" ]] && continue
        [[ "$state" == "disabled" ]] && continue
        label="$(strategy_field "$id" 2)"
        source="$(strategy_field "$id" 5)"
        tcp="$(strategy_field "$id" 3)"
        udp="$(strategy_field "$id" 4)"
        ta="${tcp:0:38}"
        ua="${udp:0:28}"
        [[ -n "$udp" ]] && ta="$ta UDP: $ua"
        printf '%-30s %-13s %-22s %s\n' "$domain" "${label:-$id}" "${source:-manual}" "$ta"
    done < <(awk -F '\t' '!/^#/ && NF >= 2 {print}' "$ROUTES" | sort -t $'\t' -k1,1)
}

show_route_detail() {
    local domain="$1" id label source tcp udp state updated list
    id="$(route_strategy "$domain")"
    if [[ -z "$id" ]]; then
        err "Домен не найден в маршрутах: $domain"
        return 1
    fi
    label="$(strategy_field "$id" 2)"
    source="$(strategy_field "$id" 5)"
    tcp="$(strategy_field "$id" 3)"
    udp="$(strategy_field "$id" 4)"
    state="$(awk -F '\t' -v d="$domain" '!/^#/ && $1 == d {print $3; exit}' "$ROUTES")"
    updated="$(awk -F '\t' -v d="$domain" '!/^#/ && $1 == d {print $4; exit}' "$ROUTES")"
    list="$LISTS_DIR/$id.txt"
    log "Домен:      $domain"
    log "Стратегия:  $id ($label)"
    log "Источник:   $source"
    log "Состояние:  $state"
    log "Обновлён:   $updated"
    log "TCP:        ${tcp:-нет}"
    log "UDP:        ${udp:-нет}"
    log "Hostlist:   $list"
}

show_status() {
    ensure_layout
    detect_nfqws
    log "${C_BOLD}Проект:${C_RESET} $PROJECT_DIR"
    log "${C_BOLD}Данные:${C_RESET} $MENU_DIR"
    log "${C_BOLD}nfqws:${C_RESET} ${NFQWS:-не найден}"
    log "${C_BOLD}config:${C_RESET} $CONFIG"
    log ""
    log "${C_BOLD}Сервисы:${C_RESET}"
    show_service_status
    log ""
    log "Доменов: $(route_count)    Стратегий: $(strategy_ids | wc -l | tr -d ' ')    Исключений: $(wc -l <"$BLACKLIST_ACTIVE" 2>/dev/null | tr -d ' ')"
    if [[ -f "$GENERATED" ]]; then
        log "Профилей в generated: $(( $(grep -o -- '--new' "$GENERATED" 2>/dev/null | wc -l) + 1 ))"
    fi
    log ""
    show_routes_table
}

list_strategies() {
    local id label source tcp udp
    if [[ -z "$(strategy_ids)" ]]; then
        warn "Стратегий пока нет."
        return 0
    fi
    printf '%-13s %-24s %-22s %s\n' "ID" "НАЗВАНИЕ" "ИСТОЧНИК" "TCP / UDP"
    printf '%-13s %-24s %-22s %s\n' "-------------" "------------------------" "----------------------" "---------"
    while IFS= read -r id; do
        label="$(strategy_field "$id" 2)"
        source="$(strategy_field "$id" 5)"
        tcp="$(strategy_field "$id" 3)"
        udp="$(strategy_field "$id" 4)"
        printf '%-13s %-24s %-22s %s\n' "$id" "${label:0:24}" "${source:0:22}" "${tcp:0:44}"
        [[ -n "$udp" ]] && printf '%-13s %-24s %-22s UDP: %s\n' "" "" "" "${udp:0:50}"
    done < <(strategy_ids)
}

parse_bat_commands() {
    local file="$1"
    awk '
        {
            line=$0
            sub(/\r$/, "", line)
            if (!cap) {
                if (line ~ /winws\.exe/) {
                    cap=1
                    sub(/^.*winws\.exe[ \t]*/, "", line)
                } else next
            }
            cont = (line ~ /\^[ \t]*$/)
            sub(/\^[ \t]*$/, "", line)
            cmd = cmd line
            if (!cont) {
                print cmd
                cmd=""
                cap=0
            }
        }
    ' "$file"
}

candidate_kind() {
    local args="$1"
    local tcp=0 udp=0
    [[ "$args" == *"--filter-tcp="* ]] && tcp=1
    [[ "$args" == *"--filter-udp="* ]] && udp=1
    if [[ $tcp -eq 1 && $udp -eq 1 ]]; then
        printf 'both'
    elif [[ $tcp -eq 1 ]]; then
        printf 'tcp'
    elif [[ $udp -eq 1 ]]; then
        printf 'udp'
    else
        printf 'any'
    fi
}

candidate_profile() {
    local raw="$1" source="$2" kind args="" tok
    local -a tokens
    read -r -a tokens <<<"$raw"
    for tok in "${tokens[@]}"; do
        [[ -z "$tok" ]] && continue
        case "$tok" in
            --wf-*|--ipset=*|--ipset-exclude=*|--hostlist=*|--hostlist-exclude=*|--hostlist-domains=*|--hostlist-exclude-domains=*)
                continue
                ;;
            --filter-tcp=*)
                [[ "$tok" == "--filter-tcp=" ]] && continue
                args+=" $tok"
                ;;
            --filter-udp=*)
                [[ "$tok" == "--filter-udp=" ]] && continue
                args+=" $tok"
                ;;
            --filter-l7=*)
                [[ "$tok" == "--filter-l7=" ]] && continue
                args+=" $tok"
                ;;
            *%*)
                continue
                ;;
            *)
                args+=" $tok"
                ;;
        esac
    done
    args="${args# }"
    args="${args//,,/,}"
    args="${args#,}"
    args="${args%,}"
    [[ -n "$args" ]] || return 1
    [[ "$args" == *"--dpi-desync"* || "$args" == *"--wssize"* || "$args" == *"--hostpad"* || "$args" == *"--split-pos"* ]] || return 1
    kind="$(candidate_kind "$args")"
    printf '%s\t%s\t%s\n' "$source" "$kind" "$args"
}

parse_bat_file() {
    local file="$1" repo_dir="$2" repo_name="$3"
    local cmd raw source idx=0 bin lists
    bin="$repo_dir/bin"
    lists="$repo_dir/lists"
    while IFS= read -r cmd; do
        [[ -n "$cmd" ]] || continue
        cmd="${cmd//%BIN%/$bin/}"
        cmd="${cmd//%LISTS%/$lists/}"
        cmd="${cmd//%GameFilterTCP%/}"
        cmd="${cmd//%GameFilterUDP%/}"
        cmd="${cmd//\"/}"
        cmd="${cmd//\^/}"
        cmd="${cmd//\\//}"
        cmd="${cmd//$'\r'/}"
        while [[ "$cmd" == *"--new"* ]]; do
            raw="${cmd%%--new*}"
            cmd="${cmd#*--new}"
            idx=$((idx + 1))
            source="$repo_name/$(basename "$file")#$idx"
            candidate_profile "$raw" "$source" || true
        done
        idx=$((idx + 1))
        source="$repo_name/$(basename "$file")#$idx"
        candidate_profile "$cmd" "$source" || true
    done < <(parse_bat_commands "$file")
}

build_candidates() {
    local tmp="$CANDIDATES.tmp.$$"
    local file src base
    local -A seen=()
    : >"$tmp"
    append_candidate() {
        local source="$1" kind="$2" args="$3"
        [[ -n "$args" ]] || return 0
        [[ -n "${seen[$args]:-}" ]] && return 0
        if [[ -n "$NFQWS" ]]; then
            local -a testargs
            read -r -a testargs <<<"$args"
            timeout 10 "$NFQWS" --dry-run --qnum=200 "${testargs[@]}" >/dev/null 2>&1 || return 0
        fi
        seen[$args]=1
        printf '%s\t%s\t%s\n' "$source" "$kind" "$args" >>"$tmp"
    }
    append_bat_file() {
        local bat="$1" dir="$2" tag="$3" src base args
        [[ -f "$bat" ]] || return 0
        while IFS=$'\t' read -r src base args; do
            [[ -n "${args:-}" ]] && append_candidate "$src" "$base" "$args"
        done < <(parse_bat_file "$bat" "$dir" "$tag")
    }
    append_bat_file "$FLOWSEAL_DIR/general.bat" "$FLOWSEAL_DIR" "flowseal"
    for file in "$FLOWSEAL_DIR"/general*.bat; do
        [[ -f "$file" && "$file" != "$FLOWSEAL_DIR/general.bat" ]] || continue
        append_bat_file "$file" "$FLOWSEAL_DIR" "flowseal"
    done
    if [[ -d "$FLOWSEAL_DIR/custom-strategies" ]]; then
        for file in "$FLOWSEAL_DIR"/custom-strategies/*.bat; do
            [[ -f "$file" ]] || continue
            append_bat_file "$file" "$FLOWSEAL_DIR" "flowseal-custom"
        done
    fi
    if [[ -d "$CUSTOM_DIR/custom-strategies" ]]; then
        for file in "$CUSTOM_DIR"/custom-strategies/*.bat; do
            [[ -f "$file" ]] || continue
            append_bat_file "$file" "$CUSTOM_DIR" "custom"
        done
    fi
    local -a builtins=(
        "--filter-tcp=80,443 --dpi-desync=fake,multisplit --dpi-desync-split-pos=method+2 --dpi-desync-fooling=md5sig"
        "--filter-tcp=80,443 --dpi-desync=fake,multidisorder --dpi-desync-split-pos=1,midsld --dpi-desync-fooling=badseq,md5sig"
        "--filter-tcp=80,443 --dpi-desync=split2 --dpi-desync-split-pos=1"
        "--filter-tcp=80,443 --dpi-desync=disorder2 --dpi-desync-split-pos=1"
        "--filter-tcp=80,443 --dpi-desync=fake,split2 --dpi-desync-split-pos=1"
        "--filter-tcp=80,443 --dpi-desync=fake,disorder2 --dpi-desync-split-pos=1"
        "--filter-tcp=80,443 --dpi-desync=multisplit --dpi-desync-split-pos=1,midsld"
        "--filter-tcp=80,443 --dpi-desync=multidisorder --dpi-desync-split-pos=1,midsld"
        "--filter-tcp=80,443 --dpi-desync=fake --dpi-desync-repeats=6"
        "--filter-udp=443 --dpi-desync=fake --dpi-desync-repeats=6"
    )
    local i=0
    for base in "${builtins[@]}"; do
        i=$((i + 1))
        append_candidate "builtin#$i" "$(candidate_kind "$base")" "$base"
    done
    mv -f "$tmp" "$CANDIDATES"
}

download_repo_pack() {
    local repo="$1" ref="$2" dest="$3" name="$4" tmp archive top
    command -v curl >/dev/null 2>&1 || { err "curl не найден"; return 1; }
    tmp="$(mktemp -d)"
    archive="$tmp/source.tar.gz"
    info "Скачивание $name ($repo/$ref)..."
    if ! curl -fL --retry 3 --connect-timeout 15 "https://github.com/$repo/archive/$ref.tar.gz" -o "$archive"; then
        rm -rf "$tmp"
        err "Не удалось скачать $name"
        return 1
    fi
    if ! tar -xzf "$archive" -C "$tmp"; then
        rm -rf "$tmp"
        err "Не удалось распаковать $name"
        return 1
    fi
    top="$(find "$tmp" -mindepth 1 -maxdepth 1 -type d | head -n1)"
    [[ -n "$top" ]] || { rm -rf "$tmp"; err "Пустой архив $name"; return 1; }
    rm -rf "$dest.new"
    mv "$top" "$dest.new"
    rm -rf "$dest"
    mv "$dest.new" "$dest"
    printf '%s\n' "$ref" >"$dest/.zapret-menu-ref"
    date +%Y-%m-%dT%H:%M:%S >"$dest/.zapret-menu-downloaded"
    rm -rf "$tmp"
    ok "$name обновлён"
}

download_strategy_packs() {
    download_repo_pack "$FLOWSEAL_REPO" "$FLOWSEAL_REF" "$FLOWSEAL_DIR" "Flowseal" || true
    download_repo_pack "$CUSTOM_REPO" "$CUSTOM_REF" "$CUSTOM_DIR" "custom" || true
    if [[ -d "$FLOWSEAL_DIR/bin" && -d "$CUSTOM_DIR" && ! -e "$CUSTOM_DIR/bin" && ! -L "$CUSTOM_DIR/bin" ]]; then
        ln -s "$FLOWSEAL_DIR/bin" "$CUSTOM_DIR/bin"
    fi
    detect_nfqws
    build_candidates
    ok "Кандидатов: $(wc -l <"$CANDIDATES" 2>/dev/null | tr -d ' ')"
}

ensure_candidates() {
    detect_nfqws
    if [[ -s "$CANDIDATES" ]]; then
        return 0
    fi
    if [[ -d "$FLOWSEAL_DIR" || -d "$CUSTOM_DIR" ]]; then
        build_candidates
    fi
    if [[ ! -s "$CANDIDATES" ]]; then
        if confirm "Пакет стратегий Flowseal ещё не скачан. Скачать сейчас?" Y; then
            download_strategy_packs
        else
            build_candidates
        fi
    fi
    [[ -s "$CANDIDATES" ]]
}

test_domain_tcp() {
    local domain="$1" code attempt max="$TEST_RETRIES" flag
    local -a flags=()
    [[ "$CHECK_IPV4" == "1" ]] && flags+=("-4")
    [[ "$CHECK_IPV6" == "1" ]] && flags+=("-6")
    [[ ${#flags[@]} -gt 0 ]] || flags=("-4")
    [[ "$max" -ge 1 ]] || max=1
    for flag in "${flags[@]}"; do
        attempt=0
        while [[ $attempt -lt $max ]]; do
            attempt=$((attempt + 1))
            code="$(curl "$flag" -sS -o /dev/null -w '%{http_code}' \
                --connect-timeout "$TEST_TIMEOUT" --max-time "$((TEST_TIMEOUT * 2))" \
                -A 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/124 Safari/537.36' \
                "https://$domain/" 2>/dev/null || true)"
            case "$code" in
                2*|3*|403|404|405|429|451) return 0 ;;
            esac
            sleep 1
        done
    done
    return 1
}

curl_has_http3() {
    curl --version 2>/dev/null | grep -qi 'HTTP3'
}

test_domain_quic() {
    local domain="$1" code flag
    local -a flags=()
    curl_has_http3 || return 1
    [[ "$CHECK_IPV4" == "1" ]] && flags+=("-4")
    [[ "$CHECK_IPV6" == "1" ]] && flags+=("-6")
    [[ ${#flags[@]} -gt 0 ]] || flags=("-4")
    for flag in "${flags[@]}"; do
        code="$(curl "$flag" -sS -o /dev/null -w '%{http_code}' --http3-only \
            --connect-timeout "$TEST_TIMEOUT" --max-time "$((TEST_TIMEOUT * 2))" \
            -A 'Mozilla/5.0' "https://$domain/" 2>/dev/null || true)"
        case "$code" in
            2*|3*|403|404|405|429|451) return 0 ;;
        esac
    done
    return 1
}

test_domain_kind() {
    local domain="$1" kind="$2"
    case "$kind" in
        tcp|any)
            test_domain_tcp "$domain"
            ;;
        udp)
            [[ "$CHECK_QUIC" == "1" ]] && test_domain_quic "$domain"
            ;;
        both)
            if test_domain_tcp "$domain"; then
                return 0
            fi
            [[ "$CHECK_QUIC" == "1" ]] && test_domain_quic "$domain"
            ;;
        *)
            return 1
            ;;
    esac
}

# ---------------------------------------------------------------- диагностика

PROBE_OK=0
PROBE_TIME="0.00"

probe_domain() {
    local domain="$1" flag="-4" out code t timeout="${TEST_TIMEOUT:-8}"
    [[ "${CHECK_IPV4:-1}" != "1" && "${CHECK_IPV6:-0}" == "1" ]] && flag="-6"
    PROBE_OK=0
    PROBE_TIME="0.00"
    out="$(curl "$flag" -sS -o /dev/null -w '%{http_code} %{time_total}' \
        --connect-timeout "$timeout" --max-time "$((timeout * 2))" \
        -A 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/124 Safari/537.36' \
        "https://$domain/" 2>/dev/null || true)"
    code="${out%% *}"
    t="${out#* }"
    [[ "$t" == "$out" || -z "$t" ]] && t=0
    case "$code" in
        2*|3*|403|404|405|429|451) PROBE_OK=1 ;;
        *) PROBE_OK=0 ;;
    esac
    printf -v PROBE_TIME '%.2f' "$t" 2>/dev/null || PROBE_TIME="0.00"
}

run_diagnostics() {
    local -a domains=()
    local d checked direct_time zap_time foreign
    local -A direct_ok=() zap_ok=() direct_sec=() zap_sec=()
    local our_was=0 orig_was=0

    load_settings
    command -v curl >/dev/null 2>&1 || { err "curl не найден"; return 1; }
    mapfile -t domains < <(route_domains)
    [[ ${#domains[@]} -gt 0 ]] || { warn "Нет доменов в маршрутах."; return 1; }

    foreign="$(other_zapret_services_active)"
    if [[ -n "$foreign" ]]; then
        foreign="${foreign//$'\n'/ }"
        err "Активны другие сервисы zapret: $foreign"
        err "Диагностика невозможна, пока они работают."
        return 1
    fi
    if [[ "${DIAG_ASSUME_YES:-0}" != "1" ]]; then
        confirm "Сервис zapret будет временно остановлен для проверки ${#domains[@]} домен(ов). Продолжить?" Y || return 1
    fi

    our_service_active && our_was=1
    original_active && orig_was=1

    info "Останавливаю zapret для проверки без обхода..."
    stop_our_service quiet || true
    [[ "$orig_was" == "1" ]] && original_stop || true
    sleep 1

    info "Проверка без zapret..."
    for d in "${domains[@]}"; do
        probe_domain "$d"
        direct_ok[$d]="$PROBE_OK"
        direct_sec[$d]="$PROBE_TIME"
        printf '  %-40s %s\n' "$d" "$([[ "$PROBE_OK" == 1 ]] && echo "OK ${PROBE_TIME}s" || echo FAIL)"
    done

    info "Запускаю zapret с текущей конфигурацией..."
    apply_managed_config no-restart || warn "Не удалось пересобрать конфигурацию"
    if start_our_service quiet && sleep 1 && our_service_active; then
        info "Проверка с zapret..."
        for d in "${domains[@]}"; do
            probe_domain "$d"
            zap_ok[$d]="$PROBE_OK"
            zap_sec[$d]="$PROBE_TIME"
            printf '  %-40s %s\n' "$d" "$([[ "$PROBE_OK" == 1 ]] && echo "OK ${PROBE_TIME}s" || echo FAIL)"
        done
    else
        warn "Сервис с zapret не поднялся — все домены отмечены как FAIL"
        for d in "${domains[@]}"; do
            zap_ok[$d]=0
            zap_sec[$d]="0.00"
        done
    fi

    stop_our_service quiet || true
    if [[ "$orig_was" == "1" ]]; then
        original_start || warn "Не удалось вернуть оригинальный $ORIGINAL_SERVICE"
    elif [[ "$our_was" == "1" ]]; then
        start_our_service quiet || warn "Не удалось вернуть $SERVICE_UNIT"
    fi

    checked="$(date '+%Y-%m-%dT%H:%M:%S')"
    {
        printf '#domain\tdirect_ok\tdirect_time\tzapret_ok\tzapret_time\tchecked_at\troute_updated\n'
        for d in "${domains[@]}"; do
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
                "$d" "${direct_ok[$d]:-0}" "${direct_sec[$d]:-0.00}" \
                "${zap_ok[$d]:-0}" "${zap_sec[$d]:-0.00}" \
                "$checked" "$(route_updated "$d")"
        done
    } >"$DIAG_FILE.tmp.$$" && mv -f "$DIAG_FILE.tmp.$$" "$DIAG_FILE"
    awk -F '\t' '!/^#/ && $4 == 0 {print $1}' "$DIAG_FILE" >"$DIAG_FAILED.tmp.$$" && mv -f "$DIAG_FAILED.tmp.$$" "$DIAG_FAILED"
    printf '%s\n' "$checked" >"$DIAG_META"
    ok "Диагностика завершена: $(wc -l <"$DIAG_FAILED" | tr -d ' ') домен(ов) не работают с zapret"
    return 0
}

show_diagnostics_table() {
    local d dok dtok zok ztok checked upd cur ds zs fails=0 total=0
    local gid gname lab printed dl
    if [[ ! -s "$DIAG_FILE" ]]; then
        warn "Диагностика ещё не запускалась."
        return 0
    fi
    local -A r_dok=() r_dtok=() r_zok=() r_ztok=() r_upd=() r_label=()
    local -a domains=() gorder=() labels=()
    local -A label_seen=()
    while IFS=$'\t' read -r d dok dtok zok ztok checked upd; do
        [[ "$d" == \#* || -z "$d" ]] && continue
        domains+=("$d")
        r_dok[$d]="$dok"
        r_dtok[$d]="$dtok"
        r_zok[$d]="$zok"
        r_ztok[$d]="$ztok"
        r_upd[$d]="$upd"
    done <"$DIAG_FILE"

    mapfile -t gorder < <(ordered_group_ids_all)
    for gid in "${gorder[@]}"; do
        gname="$(group_field "$gid" 2)"
        while IFS= read -r d; do
            [[ -n "$d" && -z "${r_label[$d]:-}" ]] && r_label[$d]="$gname"
        done < <(group_domains "$gid")
    done
    for gid in "${gorder[@]}"; do
        gname="$(group_field "$gid" 2)"
        [[ -n "${label_seen[$gname]:-}" ]] && continue
        label_seen[$gname]=1
        labels+=("$gname")
    done
    labels+=("Без списка")

    checked="$(cat "$DIAG_META" 2>/dev/null || true)"
    printf ' Последняя проверка: %s\n\n' "${checked:-неизвестно}"
    printf ' %-34s %-16s %-16s %s\n' "ДОМЕН" "БЕЗ ZAPRET" "С ZAPRET" "ИЗМЕНЕНО"
    printf ' %-34s %-16s %-16s %s\n' "----------------------------------" "----------------" "----------------" "-------------------"

    for lab in "${labels[@]}"; do
        printed=0
        for d in "${domains[@]}"; do
            dl="${r_label[$d]:-Без списка}"
            [[ "$dl" == "$lab" ]] || continue
            if [[ "$printed" == "0" ]]; then
                printf '\n%s — %s —%s\n' "$C_BOLD" "$lab" "$C_RESET"
                printed=1
            fi
            dok="${r_dok[$d]}"
            dtok="${r_dtok[$d]}"
            zok="${r_zok[$d]}"
            ztok="${r_ztok[$d]}"
            upd="${r_upd[$d]}"
            total=$((total + 1))
            if [[ "$dok" == "1" ]]; then ds="OK ${dtok}s"; else ds="FAIL"; fi
            if [[ "$zok" == "1" ]]; then zs="OK ${ztok}s"; else zs="FAIL"; fails=$((fails + 1)); fi
            cur="$(route_updated "$d")"
            [[ -n "$cur" ]] && upd="$cur"
            printf ' %-34s %-16s %-16s %s\n' "${d:0:34}" "$ds" "$zs" "${upd:0:19}"
        done
    done
    printf '\n Итог: %s домен(ов), не работают с zapret: %s\n' "$total" "$fails"
}

diagnostics_menu() {
    local -a list=()
    local failed_n
    while :; do
        clear
        menu_title "Диагностика"
        show_diagnostics_table
        failed_n=0
        [[ -s "$DIAG_FAILED" ]] && failed_n="$(wc -l <"$DIAG_FAILED" | tr -d ' ')"
        log ""
        menu_item 1 "Проверить домены (без zapret / с zapret)"
        menu_item 2 "Перебрать проблемные домены ($failed_n)"
        menu_item 3 "Перебрать все домены ($(route_count))"
        menu_item 4 "Маршруты и статус сервиса"
        menu_back
        choose
        case "$REPLY" in
            1) run_diagnostics; pause ;;
            2)
                list=()
                [[ -f "$DIAG_FAILED" ]] && mapfile -t list <"$DIAG_FAILED"
                if [[ ${#list[@]} -eq 0 ]]; then warn "Нет проблемных доменов. Сначала выполните проверку."; pause
                else autotune_queue_level_menu failed; fi ;;
            3)
                list=()
                mapfile -t list < <(route_domains)
                if [[ ${#list[@]} -eq 0 ]]; then warn "Нет доменов в маршрутах."; pause
                else autotune_queue_level_menu all; fi ;;
            4) show_status; pause ;;
            0|q|Q) return 0 ;;
            "") continue ;;
            *) warn "Нет такого пункта"; sleep 0.4 ;;
        esac
    done
}

write_test_generated() {
    local args="$1" tmp="$GENERATED.tmp.$$"
    {
        printf '# temporary autotune config\n'
        printf 'NFQWS_ENABLE=1\n'
        printf 'NFQWS_OPT='
        posix_single_quote "$args"
        printf '\n'
    } >"$tmp"
    mv -f "$tmp" "$GENERATED"
}

start_test_service() {
    local args="$1"
    write_test_generated "$args"
    stop_our_service quiet || true
    sleep 1
    TEST_ACTIVE=1
    start_our_service quiet || return 1
    sleep 1
    our_service_active
}

stop_test_service() {
    if [[ "$TEST_ACTIVE" == "1" ]]; then
        stop_our_service quiet || true
        TEST_ACTIVE=0
        sleep 1
    fi
}

acquire_autotune_lock() {
    command -v flock >/dev/null 2>&1 || return 0
    exec 8>"$MENU_DIR/autotune.lock"
    if ! flock -n 8; then
        err "Перебор уже идёт — вторая волна не запускается"
        return 1
    fi
    return 0
}

release_autotune_lock() {
    flock -u 8 2>/dev/null || true
    exec 8>&- 2>/dev/null || true
}

start_autotune() {
    local foreign
    ensure_layout
    acquire_autotune_lock || return 1
    require_nfqws || { release_autotune_lock; return 1; }
    ensure_candidates || { release_autotune_lock; return 1; }
    foreign="$(other_zapret_services_active)"
    if [[ -n "$foreign" ]]; then
        foreign="${foreign//$'\n'/ }"
        err "Активны другие сервисы zapret: $foreign"
        err "Остановите их вручную. Автоотключение чужих сервисов не выполняется."
        release_autotune_lock
        return 1
    fi
    capture_base_opt
    ensure_config_include
    rm -f "$GENERATED.pre-autotune"
    AUTOTUNE_GENERATED_EXISTED=0
    if [[ -f "$GENERATED" ]]; then
        AUTOTUNE_GENERATED_EXISTED=1
        cp -f "$GENERATED" "$GENERATED.pre-autotune"
    fi
    AUTOTUNE_ACTIVE=1
    AUTOTUNE_ORIGINAL_ACTIVE=0
    original_active && AUTOTUNE_ORIGINAL_ACTIVE=1
    stop_test_service
    original_stop || {
        err "Не удалось остановить оригинальный zapret"
        AUTOTUNE_ACTIVE=0
        AUTOTUNE_ORIGINAL_ACTIVE=0
        rm -f "$GENERATED.pre-autotune"
        release_autotune_lock
        return 1
    }
}

finish_autotune() {
    local start_it="${1:-1}" rc=0
    stop_test_service
    if ! apply_managed_config no-restart; then
        restore_pre_autotune
        restore_original_after_autotune
        AUTOTUNE_ACTIVE=0
        AUTOTUNE_GENERATED_EXISTED=0
        release_autotune_lock
        return 1
    fi
    AUTOTUNE_ACTIVE=0
    AUTOTUNE_GENERATED_EXISTED=0
    rm -f "$GENERATED.pre-autotune"
    if [[ "$start_it" == "1" ]]; then
        if ! start_our_service; then
            restore_original_after_autotune
            rc=1
        else
            sleep 1
            if ! our_service_active; then
                restore_original_after_autotune
                rc=1
            fi
        fi
    fi
    [[ "$rc" == "0" ]] && AUTOTUNE_ORIGINAL_ACTIVE=0
    release_autotune_lock
    return "$rc"
}

run_blockcheck() {
    local domain="$1" level="$2" log
    log="$LOG_DIR/blockcheck-${domain//[^A-Za-z0-9_.-]/_}-${level}-$(date +%Y%m%d-%H%M%S).log"
    info "blockcheck $level для $domain (лог: $log)"
    (
        cd "$PROJECT_DIR" || exit 1
        BATCH=1 \
        DOMAINS="$domain" \
        SCANLEVEL="$level" \
        IPVS=4 \
        ENABLE_HTTP=0 \
        ENABLE_HTTPS_TLS12=1 \
        ENABLE_HTTPS_TLS13=1 \
        ENABLE_HTTP3=0 \
        REPEATS=1 \
        SKIP_TPWS=1 \
        SKIP_IPBLOCK=1 \
        "$BLOCKCHECK"
    ) >"$log" 2>&1
    tail -n 15 "$log"
    printf '%s' "$log"
}

parse_blockcheck_strategy() {
    local log="$1"
    sed -n 's/^!!!!! .*working strategy found for ipv[46] .* : nfqws \(.*\) !!!!!$/\1/p' "$log" | head -n1
}

blockcheck_for_domain() {
    local domain="$1" mode="$2" log args kind sid
    log="$(run_blockcheck "$domain" quick)"
    args="$(parse_blockcheck_strategy "$log")"
    if [[ -z "$args" ]]; then
        warn "blockcheck quick не нашёл стратегию для $domain"
        if [[ "$mode" == "full" ]]; then
            log="$(run_blockcheck "$domain" force)"
            args="$(parse_blockcheck_strategy "$log")"
        fi
    fi
    if [[ -n "$args" ]]; then
        kind="$(candidate_kind "$args")"
        if [[ "$kind" == "udp" ]]; then
            sid="$(add_strategy "blockcheck $domain" "" "$args" "blockcheck:${mode}")"
        else
            sid="$(add_strategy "blockcheck $domain" "$args" "" "blockcheck:${mode}")"
        fi
        save_route "$domain" "$sid" "active"
        ok "Найдена стратегия для $domain ($sid)"
        return 0
    fi
    if grep -q 'working without bypass' "$log" 2>/dev/null; then
        warn "$domain доступен без обхода"
    fi
    return 1
}

normal_candidate_pass() {
    local -a domains=("$@")
    local source kind args domain i=0 resolved=0 total="${#domains[@]}"
    local -A done_domain=()
    local logfile="$LOG_DIR/autotune-normal-$(date +%Y%m%d-%H%M%S).log"
    : >"$logfile"
    info "Обычный перебор: $(wc -l <"$CANDIDATES") кандидатов, лимит $MAX_NORMAL_CANDIDATES"
    while IFS=$'\t' read -r source kind args; do
        [[ -n "${args:-}" ]] || continue
        i=$((i + 1))
        [[ $i -gt $MAX_NORMAL_CANDIDATES ]] && break
        [[ $resolved -ge $total ]] && break
        [[ "$kind" == "udp" && "$CHECK_QUIC" != "1" ]] && continue
        printf '\n[%d] %s (%s)\n' "$i" "$source" "$kind" | tee -a "$logfile"
        if ! start_test_service "$args"; then
            warn "Сервис не запустился с кандидатом $source"
            stop_test_service
            continue
        fi
        for domain in "${domains[@]}"; do
            [[ -n "${done_domain[$domain]:-}" ]] && continue
            if test_domain_kind "$domain" "$kind"; then
                local sid
                sid="$(add_strategy "$source" "$args" "" "$source")"
                save_route "$domain" "$sid" "active"
                done_domain[$domain]=1
                resolved=$((resolved + 1))
                ok "  $domain -> $sid" | tee -a "$logfile"
            else
                printf '  %s: нет\n' "$domain" | tee -a "$logfile"
            fi
        done
        stop_test_service
    done <"$CANDIDATES"
    info "Обычный перебор завершён: $resolved/$total"
}

autotune_domains() {
    local mode="${1:-full}" domain
    shift || true
    local -a domains=()
    for domain in "$@"; do
        local d
        if d="$(normalize_domain "$domain")"; then
            domains+=("$d")
        else
            warn "Пропущен некорректный домен: $domain"
        fi
    done
    [[ ${#domains[@]} -gt 0 ]] || { err "Не заданы домены"; return 1; }
    if [[ "${AUTOTUNE_ASSUME_YES:-0}" != "1" ]]; then
        if ! confirm "Остановить обход, перезапускать сервис при переборе и проверить ${#domains[@]} домен(ов)?" N; then
            return 1
        fi
    fi
    start_autotune || return 1
    normal_candidate_pass "${domains[@]}"
    local -a left=()
    for domain in "${domains[@]}"; do
        [[ -z "$(route_strategy "$domain")" ]] && left+=("$domain")
    done
    if [[ ${#left[@]} -gt 0 && "$mode" != "normal" ]]; then
        for domain in "${left[@]}"; do
            blockcheck_for_domain "$domain" "$mode" || true
        done
    fi
    if ! finish_autotune 1; then
        err "Не удалось применить итоговую конфигурацию"
        return 1
    fi
    ok "Итоговая конфигурация применена"
    for domain in "${domains[@]}"; do
        if [[ -n "$(route_strategy "$domain")" ]]; then
            show_route_detail "$domain"
        else
            warn "$domain: стратегия не найдена"
        fi
    done
}

# ---------------------------------------------------------------- авто-zapret

schedule_label() {
    case "${AUTO_ZAPRET_SCHEDULE:-off}" in
        hour) printf 'раз в час' ;;
        day) printf 'раз в день' ;;
        week) printf 'раз в неделю' ;;
        month) printf 'раз в месяц' ;;
        threshold) printf 'по порогу: работает < %s%% (проверка каждые 10 мин)' "${AUTO_ZAPRET_THRESHOLD:-50}" ;;
        *) printf 'выключено' ;;
    esac
}

mode_label() {
    case "${AUTO_ZAPRET_MODE:-full}" in
        normal) printf 'обычный' ;;
        quick) printf 'обычный + quick' ;;
        *) printf 'обычный + quick + force' ;;
    esac
}

auto_domains() {
    if [[ "${AUTO_ZAPRET_DOMAINS:-failed}" == "all" ]]; then
        route_domains
    else
        [[ -f "$DIAG_FAILED" ]] && cat "$DIAG_FAILED"
    fi
}

auto_domains_label() {
    local n
    if [[ "${AUTO_ZAPRET_DOMAINS:-failed}" == "all" ]]; then
        printf 'все домены (%s)' "$(route_count)"
    else
        n=0
        [[ -s "$DIAG_FAILED" ]] && n="$(wc -l <"$DIAG_FAILED" | tr -d ' ')"
        printf 'проблемные после диагностики (%s)' "$n"
    fi
}

next_mode() {
    case "${AUTO_ZAPRET_MODE:-full}" in
        normal) AUTO_ZAPRET_MODE=quick ;;
        quick) AUTO_ZAPRET_MODE=full ;;
        *) AUTO_ZAPRET_MODE=normal ;;
    esac
}

auto_timer_active() {
    is_systemd && systemctl is-active --quiet "$AUTO_TIMER"
}

write_auto_units() {
    local oncal delay="5m"
    case "${AUTO_ZAPRET_SCHEDULE:-off}" in
        hour) oncal="hourly" ;;
        day) oncal="daily" ;;
        week) oncal="weekly" ;;
        month) oncal="monthly" ;;
        threshold) oncal="*:0/10"; delay="30s" ;;
        *) return 0 ;;
    esac
    mkdir -p "$UNIT_DIR"
    cat >"$AUTO_SERVICE_FILE" <<EOF
[Unit]
Description=zapret automatic autotune
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
Environment=WS_USER=$PROJECT_OWNER
ExecStart=/usr/bin/env bash "$SCRIPT_PATH" autotune-auto
TimeoutStartSec=0
EOF
    cat >"$AUTO_TIMER_FILE" <<EOF
[Unit]
Description=zapret automatic autotune timer

[Timer]
OnCalendar=$oncal
Persistent=true
RandomizedDelaySec=$delay
Unit=$AUTO_SERVICE

[Install]
WantedBy=timers.target
EOF
    chmod 644 "$AUTO_SERVICE_FILE" "$AUTO_TIMER_FILE"
}

auto_apply_schedule() {
    is_systemd || { err "Для авто-режима нужен systemd (таймер)."; return 1; }
    systemctl stop "$AUTO_TIMER" >/dev/null 2>&1 || true
    systemctl disable "$AUTO_TIMER" >/dev/null 2>&1 || true
    if [[ "${AUTO_ZAPRET_SCHEDULE:-off}" == "off" ]]; then
        rm -f "/etc/systemd/system/$AUTO_TIMER" "/etc/systemd/system/$AUTO_SERVICE"
        systemctl daemon-reload
        ok "Авто-перебор выключен"
        return 0
    fi
    write_auto_units
    ln -sfn "$AUTO_SERVICE_FILE" "/etc/systemd/system/$AUTO_SERVICE"
    ln -sfn "$AUTO_TIMER_FILE" "/etc/systemd/system/$AUTO_TIMER"
    systemctl daemon-reload
    if ! systemctl enable --now "$AUTO_TIMER" >/dev/null 2>&1; then
        err "Не удалось включить таймер $AUTO_TIMER"
        return 1
    fi
    ok "Авто-перебор: $(schedule_label)"
    return 0
}

auto_threshold_pass() {
    local n="${AUTO_ZAPRET_THRESHOLD:-50}"
    local d dok dtok zok ztok checked upd
    local direct_ok=0 zap_fail=0 zap_ok=0 total=0 percent
    if ! [[ "$n" =~ ^[0-9]+$ ]] || [[ "$n" -lt 1 || "$n" -gt 100 ]]; then
        n=50
    fi

    DIAG_ASSUME_YES=1 run_diagnostics || { log "Диагностика не удалась — жду следующей проверки"; return 0; }
    while IFS=$'\t' read -r d dok dtok zok ztok checked upd; do
        [[ "$d" == \#* || -z "$d" ]] && continue
        total=$((total + 1))
        [[ "$dok" == "1" ]] && direct_ok=$((direct_ok + 1))
        if [[ "$zok" == "1" ]]; then
            zap_ok=$((zap_ok + 1))
        else
            zap_fail=$((zap_fail + 1))
        fi
    done <"$DIAG_FILE"

    if [[ "$direct_ok" -eq 0 ]]; then
        log "Ни один домен не отвечает без zapret — похоже, интернета нет. Жду."
        return 0
    fi
    if [[ "$total" -eq 0 ]]; then
        log "Нет доменов для проверки"
        return 0
    fi
    percent=$((zap_ok * 100 / total))
    if [[ "$percent" -ge "$n" ]]; then
        log "Работает $zap_ok из $total ($percent%) — не меньше порога $n%, перебор не нужен"
        return 0
    fi

    local -a failed=()
    mapfile -t failed <"$DIAG_FAILED"
    [[ ${#failed[@]} -gt 0 ]] || return 0
    log "Работает $zap_ok из $total ($percent% < $n%) — запускаю перебор ${#failed[@]} домен(ов)"
    export AUTOTUNE_ASSUME_YES=1
    autotune_queued "$AUTO_ZAPRET_MODE" failed
}

autotune_auto() {
    ensure_layout
    load_settings
    detect_nfqws

    # Не мешаем открытому интерактивному меню.
    if command -v flock >/dev/null 2>&1; then
        exec 7>"$MENU_DIR/lock"
        if ! flock -n 7; then
            log "Меню открыто — авто-перебор пропущен"
            return 0
        fi
    fi

    if [[ "${AUTO_ZAPRET_SCHEDULE:-off}" == "threshold" ]]; then
        auto_threshold_pass
        return
    fi

    log "Авто-перебор $(date '+%Y-%m-%d %H:%M'), уровень: $(mode_label)"
    export AUTOTUNE_ASSUME_YES=1
    autotune_queued "$AUTO_ZAPRET_MODE" "${AUTO_ZAPRET_DOMAINS:-failed}"
}

schedule_menu() {
    local v
    while :; do
        clear
        menu_title "Частота авто-перебора"
        printf ' Сейчас: %s\n\n' "$(schedule_label)"
        menu_item 1 "Выключить"
        menu_item 2 "Раз в час"
        menu_item 3 "Раз в день"
        menu_item 4 "Раз в неделю"
        menu_item 5 "Раз в месяц"
        menu_item 6 "По порогу работающих доменов (сейчас < ${AUTO_ZAPRET_THRESHOLD:-50}%)"
        menu_back
        choose
        case "$REPLY" in
            1) AUTO_ZAPRET_SCHEDULE=off ;;
            2) AUTO_ZAPRET_SCHEDULE=hour ;;
            3) AUTO_ZAPRET_SCHEDULE=day ;;
            4) AUTO_ZAPRET_SCHEDULE=week ;;
            5) AUTO_ZAPRET_SCHEDULE=month ;;
            6)
                printf 'Порог N%% (запускать перебор, если работает меньше N%% доменов): '
                read -r v
                if ! [[ "$v" =~ ^[0-9]+$ ]] || [[ "$v" -lt 1 || "$v" -gt 100 ]]; then
                    err "Нужно целое число от 1 до 100"
                    pause
                    continue
                fi
                AUTO_ZAPRET_THRESHOLD="$v"
                AUTO_ZAPRET_SCHEDULE=threshold ;;
            0|q|Q) return 0 ;;
            "") continue ;;
            *) warn "Нет такого пункта"; sleep 0.4; continue ;;
        esac
        save_settings
        auto_apply_schedule
        pause
        return 0
    done
}

auto_menu() {
    local next_run
    load_settings
    while :; do
        clear
        menu_title "Авто-zapret"
        printf ' Частота:     %s\n' "$(schedule_label)"
        printf ' Домены:      %s\n' "$(auto_domains_label)"
        printf ' Уровень:     %s\n' "$(mode_label)"
        printf ' Диагностика: %s\n' "$([[ -s "$DIAG_META" ]] && cat "$DIAG_META" || echo 'не запускалась')"
        if is_systemd; then
            next_run="$(systemctl list-timers "$AUTO_TIMER" --no-pager 2>/dev/null | awk 'NR==2 {print $1" "$2" "$3}')"
            printf ' Таймер:   %s%s\n' "$(auto_timer_active && printf 'активен' || printf 'не активен')" "${next_run:+   следующий запуск: $next_run}"
        else
            printf ' Таймер:   systemd не обнаружен — авто-режим недоступен\n'
        fi
        log ""
        menu_item 1 "Выбор частоты запуска"
        menu_item 2 "Домены по умолчанию (проблемные / все)"
        menu_item 3 "Уровень перебора (переключить)"
        menu_item 4 "Применить расписание"
        menu_item 5 "Запустить авто-перебор сейчас"
        menu_item 6 "Очередь перебора списков"
        menu_back
        choose
        case "$REPLY" in
            1) schedule_menu; continue ;;
            2) [[ "${AUTO_ZAPRET_DOMAINS:-failed}" == "all" ]] && AUTO_ZAPRET_DOMAINS=failed || AUTO_ZAPRET_DOMAINS=all
               save_settings; continue ;;
            3) next_mode; save_settings; continue ;;
            4) save_settings; auto_apply_schedule; pause ;;
            5) autotune_queue_level_menu "${AUTO_ZAPRET_DOMAINS:-failed}" ;;
            6) queue_menu ;;
            0|q|Q) save_settings; return 0 ;;
            "") continue ;;
            *) warn "Нет такого пункта"; sleep 0.4 ;;
        esac
    done
}

manual_add_domain() {
    local domain id choice tcp udp label sid
    printf 'Домен: '
    read -r domain
    domain="$(normalize_domain "$domain" || true)"
    [[ -n "$domain" ]] || { err "Некорректный домен"; return 1; }
    list_strategies
    printf '\nID стратегии (или new): '
    read -r choice
    if [[ "$choice" == "new" ]]; then
        printf 'Название стратегии: '
        read -r label
        printf 'TCP-аргументы (можно пусто): '
        read -r tcp
        printf 'UDP-аргументы (можно пусто): '
        read -r udp
        [[ -n "$tcp$udp" ]] || { err "Нужны TCP или UDP аргументы"; return 1; }
        sid="$(add_strategy "${label:-manual}" "$tcp" "$udp" "manual")"
    else
        sid="$choice"
        [[ -n "$(strategy_field "$sid" 1)" ]] || { err "Нет такой стратегии"; return 1; }
    fi
    save_route "$domain" "$sid" "active"
    ok "Маршрут добавлен: $domain -> $sid"
    if confirm "Применить конфигурацию и перезапустить adaptive-сервис?" Y; then
        apply_managed_config
    fi
}

edit_strategy_domains() {
    local id list domains file count
    list_strategies
    printf '\nID стратегии: '
    read -r id
    [[ -n "$(strategy_field "$id" 1)" ]] || { err "Нет такой стратегии"; return 1; }
    list="$LISTS_DIR/$id.txt"
    mkdir -p "$LISTS_DIR"
    if [[ ! -f "$list" ]]; then
        strategy_domains "$id" >"$list"
    fi
    edit_file "$list" || return 1
    file="$MENU_DIR/edit-domains-$id.txt"
    count="$(sanitize_domains_to_file "$list" "$file")"
    remove_strategy_routes "$id"
    while IFS= read -r domains; do
        [[ -n "$domains" ]] && save_route "$domains" "$id" "active"
    done <"$file"
    rm -f "$file"
    ok "Домены стратегии обновлены: $count"
    if confirm "Применить конфигурацию?" Y; then
        apply_managed_config
    fi
}

edit_blacklist() {
    local before after
    before="$(wc -l <"$BLACKLIST_ACTIVE" 2>/dev/null | tr -d ' ')"
    edit_file "$BLACKLIST" || return 1
    sync_list_files
    after="$(wc -l <"$BLACKLIST_ACTIVE" 2>/dev/null | tr -d ' ')"
    ok "Исключения: было $before, стало $after"
    if [[ "$after" != "0" ]]; then
        local d
        for d in $(cat "$BLACKLIST_ACTIVE"); do
            if [[ -n "$(route_strategy "$d")" ]]; then
                warn "Домен $d есть и в маршрутах, и в исключениях — исключение имеет приоритет"
            fi
        done
    fi
    if confirm "Применить конфигурацию?" Y; then
        apply_managed_config
    fi
}

show_blacklist() {
    if [[ -s "$BLACKLIST_ACTIVE" ]]; then
        cat "$BLACKLIST_ACTIVE"
    else
        warn "Чёрный список пуст."
    fi
}

show_groups_table() {
    local id name mode enabled applied strategy updated i=0 n
    printf ' %-3s %-26s %-12s %-5s %-8s %s\n' "#" "ИМЯ" "ТИП" "ВКЛ" "ДОМЕНОВ" "СТРАТЕГИЯ"
    printf ' %-3s %-26s %-12s %-5s %-8s %s\n' "---" "--------------------------" "------------" "-----" "--------" "-------------"
    while IFS=$'\t' read -r id name mode enabled applied strategy updated; do
        [[ "$id" == \#* || -z "$id" ]] && continue
        i=$((i + 1))
        n="$(group_count "$id")"
        printf ' %-3s %-26s %-12s %-5s %-8s %s\n' "$i" "${name:0:26}" \
            "$([[ "$mode" == "exclude" ]] && printf 'исключ.' || printf 'обход')" \
            "$([[ "$enabled" == "1" ]] && printf 'да' || printf 'нет')" "$n" "${strategy:--}"
    done <"$GROUPS_FILE"
    [[ $i -gt 0 ]] || warn "Списков пока нет."
}

group_choose_id() {
    local idx id
    printf 'Номер списка: '
    read -r idx
    id="$(group_ids_by_index "$idx")" || { err "Нет такого списка"; return 1; }
    printf '%s' "$id"
}

group_apply_changes() {
    sync_list_files
    if ! apply_managed_config; then
        err "Не удалось применить конфигурацию"
        return 1
    fi
    ok "Конфигурация обновлена"
}

edit_group_domains() {
    local id="$1" f
    f="$(group_file "$id")"
    [[ -f "$f" ]] || : >"$f"
    edit_file "$f" || return 1
    sanitize_domains_to_file "$f" "$f.tmp.$$" >/dev/null 2>&1 || true
    [[ -f "$f.tmp.$$" ]] && mv -f "$f.tmp.$$" "$f"
    ok "Домены сохранены: $(group_count "$id")"
    if [[ "$(group_field "$id" 4)" == "1" ]]; then
        group_apply_changes
    else
        sync_list_files
        ok "Список выключен — конфигурация не менялась"
    fi
}

group_create() {
    local name mode id f
    printf 'Имя списка: '
    read -r name
    [[ -n "${name//[[:space:]]/}" ]] || { err "Пустое имя"; return 1; }
    log "1) Обход (включать в zapret)"
    log "2) Исключение (не обрабатывать zapret)"
    choose
    case "$REPLY" in
        1) mode=bypass ;;
        2) mode=exclude ;;
        *) return 1 ;;
    esac
    id="$(group_slug "$name")"
    f="$(group_file "$id")"
    : >"$f"
    printf '%s\t%s\t%s\t0\t0\t-\t%s\n' "$id" "$name" "$mode" "$(date '+%Y-%m-%dT%H:%M:%S')" >>"$GROUPS_FILE"
    ok "Список создан: $name"
    if confirm "Открыть редактор доменов сейчас?" Y; then
        edit_group_domains "$id"
    fi
}

group_rename() {
    local id="$1" name
    printf 'Новое имя: '
    read -r name
    [[ -n "${name//[[:space:]]/}" ]] || { err "Пустое имя"; return 1; }
    group_set "$id" 2 "$name"
    group_set "$id" 7 "$(date '+%Y-%m-%dT%H:%M:%S')"
    ok "Переименовано: $name"
}

group_toggle() {
    local id="$1" enabled
    enabled="$(group_field "$id" 4)"
    if [[ "$enabled" == "1" ]]; then
        group_set "$id" 4 0
        ok "Список выключен"
    else
        group_set "$id" 4 1
        group_set "$id" 5 1
        ok "Список включён"
    fi
    group_set "$id" 7 "$(date '+%Y-%m-%dT%H:%M:%S')"
    group_apply_changes
}

group_set_strategy() {
    local id="$1" sid
    [[ "$(group_field "$id" 3)" == "bypass" ]] || { warn "Стратегия нужна только для списков обхода."; return 1; }
    list_strategies
    printf '\nID стратегии (пусто — сбросить): '
    read -r sid
    if [[ -n "$sid" && -z "$(strategy_field "$sid" 1)" ]]; then
        err "Нет такой стратегии"
        return 1
    fi
    [[ -n "$sid" ]] || sid="-"
    group_set "$id" 6 "$sid"
    group_set "$id" 7 "$(date '+%Y-%m-%dT%H:%M:%S')"
    ok "Стратегия списка: $([[ "$sid" == "-" ]] && printf 'не задана' || printf '%s' "$sid")"
    [[ "$(group_field "$id" 4)" == "1" ]] && group_apply_changes
}

group_autotune() {
    local id="$1"
    local -a list=()
    mapfile -t list < <(group_domains "$id")
    [[ ${#list[@]} -gt 0 ]] || { warn "Список пуст."; pause; return 1; }
    autotune_level_menu "${list[@]}"
    group_apply_changes >/dev/null 2>&1 || true
}

group_delete() {
    local id="$1" mode applied d
    mode="$(group_field "$id" 3)"
    applied="$(group_field "$id" 5)"
    confirm "Удалить список '$(group_field "$id" 2)'?" N || return 0
    if [[ "$mode" == "bypass" && "$applied" == "1" ]]; then
        while IFS= read -r d; do
            [[ -n "$d" && -n "$(route_strategy "$d")" ]] && set_route_state "$d" disabled
        done < <(group_domains "$id")
    fi
    rm -f "$(group_file "$id")"
    awk -F '\t' -v id="$id" '/^#/ || $1 != id' "$GROUPS_FILE" >"$GROUPS_FILE.tmp.$$" && mv -f "$GROUPS_FILE.tmp.$$" "$GROUPS_FILE"
    ok "Список удалён"
    group_apply_changes || true
}

group_open_menu() {
    local id="$1" name mode enabled applied strategy updated n pending d
    while :; do
        name="$(group_field "$id" 2)"
        mode="$(group_field "$id" 3)"
        enabled="$(group_field "$id" 4)"
        applied="$(group_field "$id" 5)"
        strategy="$(group_field "$id" 6)"
        n="$(group_count "$id")"
        pending=0
        if [[ "$mode" == "bypass" ]]; then
            while IFS= read -r d; do
                [[ -n "$d" && -z "$(route_strategy "$d")" ]] && pending=$((pending + 1))
            done < <(group_domains "$id")
        fi
        clear
        menu_title "Список: $name"
        printf ' Тип: %s   Включён: %s   Доменов: %s\n' \
            "$([[ "$mode" == "exclude" ]] && printf 'исключение' || printf 'обход')" \
            "$([[ "$enabled" == "1" ]] && printf 'да' || printf 'нет')" "$n"
        [[ "$mode" == "bypass" ]] && printf ' Без стратегии: %s   Стратегия списка: %s\n' "$pending" "${strategy:--}"
        log ""
        menu_item 1 "Показать домены"
        menu_item 2 "Редактировать домены"
        menu_item 3 "Переименовать"
        menu_item 4 "$([[ "$enabled" == "1" ]] && printf 'Выключить' || printf 'Включить')"
        if [[ "$mode" == "bypass" ]]; then
            menu_item 5 "Назначить стратегию списка"
            menu_item 6 "Перебрать домены списка"
        fi
        menu_item 7 "Удалить список"
        menu_back
        choose
        case "$REPLY" in
            1) group_domains "$id"; pause ;;
            2) edit_group_domains "$id"; pause ;;
            3) group_rename "$id"; pause ;;
            4) group_toggle "$id"; pause ;;
            5) [[ "$mode" == "bypass" ]] && { group_set_strategy "$id"; pause; } ;;
            6) [[ "$mode" == "bypass" ]] && group_autotune "$id" ;;
            7) group_delete "$id"; return 0 ;;
            0|q|Q) return 0 ;;
            "") continue ;;
            *) warn "Нет такого пункта"; sleep 0.4 ;;
        esac
    done
}

queue_menu() {
    local a b i id name en n
    local -a ids=()
    while :; do
        clear
        menu_title "Очередь перебора списков"
        mapfile -t ids < <(ordered_bypass_groups)
        i=0
        for id in "${ids[@]}"; do
            i=$((i + 1))
            name="$(group_field "$id" 2)"
            en="$(group_field "$id" 4)"
            n="$(group_count "$id")"
            printf ' %2d) %-24s %-4s %s домен(ов)\n' "$i" "${name:0:24}" \
                "$([[ "$en" == "1" ]] && printf 'вкл' || printf 'выкл')" "$n"
        done
        [[ $i -gt 0 ]] || warn "Списков обхода нет."
        log ""
        log "Переместить: <номер> <новое место>, например: 9 1"
        log "0 — сбросить порядок, q — назад"
        printf '> '
        read -r a b
        case "$a" in
            "" ) continue ;;
            q|Q) return 0 ;;
            0) : >"$GROUPS_ORDER"; ensure_group_order; continue ;;
        esac
        if ! [[ "$a" =~ ^[0-9]+$ && "$b" =~ ^[0-9]+$ ]]; then
            warn "Нужны два номера"
            sleep 0.6
            continue
        fi
        if group_order_move "$a" "$b"; then
            ok "Список $a перемещён на место $b"
            sleep 0.4
        else
            sleep 0.6
        fi
    done
}

groups_menu() {
    local id
    while :; do
        clear
        menu_title "Списки доменов"
        show_groups_table
        log ""
        menu_item 1 "Обновить"
        menu_item 2 "Создать список"
        menu_item 3 "Открыть список"
        menu_item 4 "Очередь перебора списков"
        menu_item 5 "Отдельные домены-исключения (старое)"
        menu_back
        choose
        case "$REPLY" in
            1) continue ;;
            2) group_create; pause ;;
            3) id="$(group_choose_id)" && group_open_menu "$id" ;;
            4) queue_menu ;;
            5) blacklist_menu ;;
            0|q|Q) return 0 ;;
            "") continue ;;
            *) warn "Нет такого пункта"; sleep 0.4 ;;
        esac
    done
}

settings_menu() {
    local v
    load_settings
    while :; do
        clear
        menu_title "Настройки"
        printf '   1) Таймаут проверки ............ %s сек\n' "$TEST_TIMEOUT"
        printf '   2) Повторы проверки ............ %s\n' "$TEST_RETRIES"
        printf '   3) Лимит кандидатов ............ %s\n' "$MAX_NORMAL_CANDIDATES"
        printf '   4) Проверка IPv4 ............... %s\n' "$(onoff "$CHECK_IPV4")"
        printf '   5) Проверка IPv6 ............... %s\n' "$(onoff "$CHECK_IPV6")"
        printf '   6) Проверка QUIC ............... %s\n' "$(onoff "$CHECK_QUIC")"
        printf '   7) Автоперезапуск .............. %s\n' "$(onoff "$AUTO_RESTART")"
        printf '   8) Репозитории стратегий ....... Flowseal/%s, custom/%s\n' "$FLOWSEAL_REF" "$CUSTOM_REF"
        printf '   9) Перечитать NFQWS_OPT из config\n'
        menu_back
        choose
        case "$REPLY" in
            1) printf 'Таймаут: '; read -r v; [[ "$v" =~ ^[0-9]+$ ]] && TEST_TIMEOUT="$v" ;;
            2) printf 'Повторы: '; read -r v; [[ "$v" =~ ^[0-9]+$ ]] && TEST_RETRIES="$v" ;;
            3) printf 'Лимит: '; read -r v; [[ "$v" =~ ^[0-9]+$ ]] && MAX_NORMAL_CANDIDATES="$v" ;;
            4) [[ "$CHECK_IPV4" == "1" ]] && CHECK_IPV4=0 || CHECK_IPV4=1 ;;
            5) [[ "$CHECK_IPV6" == "1" ]] && CHECK_IPV6=0 || CHECK_IPV6=1 ;;
            6) [[ "$CHECK_QUIC" == "1" ]] && CHECK_QUIC=0 || CHECK_QUIC=1 ;;
            7) [[ "$AUTO_RESTART" == "1" ]] && AUTO_RESTART=0 || AUTO_RESTART=1 ;;
            8) repos_menu; continue ;;
            9) reset_base_opt ;;
            0|q|Q) save_settings; return 0 ;;
            "") continue ;;
            *) warn "Нет такого пункта"; sleep 0.4; continue ;;
        esac
        save_settings
    done
}

repos_menu() {
    local v
    load_settings
    while :; do
        clear
        menu_title "Репозитории стратегий"
        printf '   1) Flowseal repo ....... %s\n' "$FLOWSEAL_REPO"
        printf '   2) Flowseal ref ........ %s\n' "$FLOWSEAL_REF"
        printf '   3) Custom repo ......... %s\n' "$CUSTOM_REPO"
        printf '   4) Custom ref .......... %s\n' "$CUSTOM_REF"
        menu_back
        choose
        case "$REPLY" in
            1) printf 'Repo: '; read -r v; [[ -n "$v" ]] && FLOWSEAL_REPO="$v" ;;
            2) printf 'Ref: '; read -r v; [[ -n "$v" ]] && FLOWSEAL_REF="$v" ;;
            3) printf 'Repo: '; read -r v; [[ -n "$v" ]] && CUSTOM_REPO="$v" ;;
            4) printf 'Ref: '; read -r v; [[ -n "$v" ]] && CUSTOM_REF="$v" ;;
            0|q|Q) save_settings; return 0 ;;
            "") continue ;;
            *) warn "Нет такого пункта"; sleep 0.4; continue ;;
        esac
        save_settings
    done
}

read_domain() {
    local d
    printf 'Домен: '
    read -r d
    normalize_domain "$d" 2>/dev/null || true
}

domains_menu() {
    local d
    while :; do
        clear
        menu_title "Домены и стратегии"
        printf ' Маршрутов: %s\n\n' "$(route_count)"
        menu_item 1 "Показать маршруты"
        menu_item 2 "Подробно о домене"
        menu_item 3 "Добавить/переназначить домен"
        menu_item 4 "Удалить домен"
        menu_item 5 "Перетестировать домен"
        menu_item 6 "Показать стратегии"
        menu_item 7 "Редактировать домены стратегии"
        menu_back
        choose
        case "$REPLY" in
            1) show_routes_table; pause ;;
            2) d="$(read_domain)"; [[ -n "$d" ]] && show_route_detail "$d"; pause ;;
            3) manual_add_domain; pause ;;
            4) d="$(read_domain)"; [[ -n "$d" ]] && { delete_route "$d"; ok "Удалено: $d"; apply_managed_config; }; pause ;;
            5) d="$(read_domain)"; [[ -n "$d" ]] && autotune_domains full "$d"; pause ;;
            6) list_strategies; pause ;;
            7) edit_strategy_domains; pause ;;
            0|q|Q) return 0 ;;
            "") continue ;;
            *) warn "Нет такого пункта"; sleep 0.4 ;;
        esac
    done
}

blacklist_menu() {
    local d
    while :; do
        clear
        menu_title "Исключения"
        printf ' Домены отсюда не обрабатываются nfqws. Сейчас: %s\n\n' "$(wc -l <"$BLACKLIST_ACTIVE" 2>/dev/null | tr -d ' ')"
        menu_item 1 "Показать"
        menu_item 2 "Редактировать"
        menu_item 3 "Добавить домен"
        menu_item 4 "Удалить домен"
        menu_back
        choose
        case "$REPLY" in
            1) show_blacklist; pause ;;
            2) edit_blacklist; pause ;;
            3) d="$(read_domain)"; [[ -n "$d" ]] && { printf '%s\n' "$d" >>"$BLACKLIST"; sync_list_files; ok "Добавлено: $d"; }; pause ;;
            4) d="$(read_domain)"; [[ -n "$d" ]] && { sed -i "\#^$d\$#d" "$BLACKLIST"; sync_list_files; ok "Удалено: $d"; }; pause ;;
            0|q|Q) return 0 ;;
            "") continue ;;
            *) warn "Нет такого пункта"; sleep 0.4 ;;
        esac
    done
}

service_menu() {
    local auto
    while :; do
        clear
        menu_title "Сервис"
        show_service_status
        if is_systemd && service_enabled "$SERVICE_UNIT"; then auto="включён"; else auto="выключен"; fi
        log ""
        if original_active; then
            warn "Оригинальный $ORIGINAL_SERVICE активен — остановите его вручную:"
            warn "  systemctl stop $ORIGINAL_SERVICE && systemctl disable $ORIGINAL_SERVICE"
            log ""
        fi
        menu_item 1 "Статус"
        menu_item 2 "Запустить"
        menu_item 3 "Остановить"
        menu_item 4 "Перезапустить"
        menu_item 5 "Автозапуск: $auto"
        menu_item 6 "Зарегистрировать/обновить systemd-юнит"
        menu_item 7 "Журнал сервиса"
        menu_item 8 "Удалить systemd-юнит"
        menu_back
        choose
        case "$REPLY" in
            1) show_service_status; pause ;;
            2) start_our_service && ok "Запущено" || err "Ошибка запуска"; pause ;;
            3) stop_our_service && ok "Остановлено"; pause ;;
            4) restart_our_service && ok "Перезапущено" || err "Ошибка перезапуска"; pause ;;
            5)
                if is_systemd && service_enabled "$SERVICE_UNIT"; then
                    disable_unit && ok "Автозапуск выключен" || err "Ошибка"
                else
                    unit_installed || register_unit
                    enable_unit && ok "Автозапуск включён" || err "Ошибка"
                fi
                pause ;;
            6) install_unit_only; pause ;;
            7) show_our_logs; pause ;;
            8) confirm "Удалить systemd-юнит нашего сервиса?" N && unregister_unit; pause ;;
            0|q|Q) return 0 ;;
            "") continue ;;
            *) warn "Нет такого пункта"; sleep 0.4 ;;
        esac
    done
}

show_our_logs() {
    if is_systemd && unit_installed; then
        journalctl -u "$SERVICE_UNIT" -n 120 --no-pager
    else
        warn "Юнит не установлен. Используйте системный журнал или запустите сервис через systemd."
    fi
}

deps_menu() {
    while :; do
        clear
        menu_title "Зависимости и стратегии"
        detect_nfqws
        printf ' nfqws: %s\n Кандидатов: %s\n\n' "${NFQWS:-не найден}" "$(wc -l <"$CANDIDATES" 2>/dev/null | tr -d ' ')"
        menu_item 1 "Собрать nfqws (make systemd)"
        menu_item 2 "Скачать/обновить стратегии Flowseal и custom"
        menu_item 3 "Пересобрать список кандидатов из кэша"
        menu_item 4 "Показать кандидатов"
        menu_item 5 "Очистить кэш стратегий"
        menu_back
        choose
        case "$REPLY" in
            1) build_engine; pause ;;
            2) download_strategy_packs; pause ;;
            3) detect_nfqws; build_candidates; ok "Кандидатов: $(wc -l <"$CANDIDATES" | tr -d ' ')"; pause ;;
            4) [[ -f "$CANDIDATES" ]] && cat "$CANDIDATES" || warn "Кандидатов нет"; pause ;;
            5) confirm "Удалить кэш стратегий?" N && { rm -rf "$FLOWSEAL_DIR" "$CUSTOM_DIR" "$CANDIDATES"; ok "Очищено"; }; pause ;;
            0|q|Q) return 0 ;;
            "") continue ;;
            *) warn "Нет такого пункта"; sleep 0.4 ;;
        esac
    done
}

build_engine() {
    command -v make >/dev/null 2>&1 || { err "make не найден"; return 1; }
    info "Сборка nfqws..."
    if make -C "$PROJECT_DIR" systemd; then
        detect_nfqws
        ok "Готово: ${NFQWS:-nfqws не найден}"
    else
        err "Сборка не удалась"
        return 1
    fi
}

update_from_fork() {
    local archive tmp top
    backup_state
    if [[ -d "$PROJECT_DIR/.git" ]] && command -v git >/dev/null 2>&1; then
        git -C "$PROJECT_DIR" fetch origin master || { err "git fetch не удался"; return 1; }
        if [[ -n "$(git -C "$PROJECT_DIR" status --porcelain --untracked-files=no)" ]]; then
            err "Есть локальные изменения в отслеживаемых файлах. Закоммитьте или уберите их."
            git -C "$PROJECT_DIR" status --short --untracked-files=no
            return 1
        fi
        if ! git -C "$PROJECT_DIR" pull --ff-only origin master; then
            err "Обновление не удалось"
            return 1
        fi
        ok "Проект обновлён из fork"
        return 0
    fi
    command -v curl >/dev/null 2>&1 || { err "curl не найден"; return 1; }
    tmp="$(mktemp -d)"
    archive="$tmp/repo.tar.gz"
    info "Скачивание архива форка..."
    if ! curl -fL --retry 3 "https://github.com/stalker99699/zapret-adaptive-linux/archive/refs/heads/master.tar.gz" -o "$archive"; then
        rm -rf "$tmp"
        err "Не удалось скачать архив"
        return 1
    fi
    tar -xzf "$archive" -C "$tmp" || { rm -rf "$tmp"; return 1; }
    top="$(find "$tmp" -mindepth 1 -maxdepth 1 -type d | head -n1)"
    [[ -n "$top" ]] || { rm -rf "$tmp"; return 1; }
    cp -a "$top"/. "$PROJECT_DIR"/
    rm -rf "$tmp"
    ok "Проект обновлён из архива fork"
}

maintenance_menu() {
    while :; do
        clear
        menu_title "Обслуживание"
        if [[ -d "$PROJECT_DIR/.git" ]]; then
            printf ' %sВетка:%s %s   %sКоммит:%s %s\n' "$C_BOLD" "$C_RESET" \
                "$(git -C "$PROJECT_DIR" branch --show-current 2>/dev/null)" \
                "$C_BOLD" "$C_RESET" "$(git -C "$PROJECT_DIR" log -1 --oneline 2>/dev/null)"
        fi
        log ""
        menu_item 1 "Обновить проект из форка"
        menu_item 2 "Зависимости и стратегии"
        menu_item 3 "Сделать backup состояния и config"
        menu_item 4 "Показать последние backups"
        menu_item 5 "Диагностика"
        menu_back
        choose
        case "$REPLY" in
            1) update_from_fork; pause ;;
            2) deps_menu ;;
            3) backup_state; ok "Backup создан"; pause ;;
            4) ls -1t "$BACKUP_DIR" | head -n 30; pause ;;
            5) status_menu ;;
            0|q|Q) return 0 ;;
            "") continue ;;
            *) warn "Нет такого пункта"; sleep 0.4 ;;
        esac
    done
}

status_menu() {
    local opt
    clear
    menu_title "Статус и диагностика"
    show_status
    log ""
    log "config include:"
    grep -A3 -B1 'zapret-menu managed' "$CONFIG" 2>/dev/null || warn "include не добавлен"
    log ""
    log "generated.conf:"
    [[ -f "$GENERATED" ]] && sed -n '1,20p' "$GENERATED" || warn "generated.conf отсутствует"
    log ""
    log "Наши PID:"
    our_pids || true
    log ""
    log "Проверка nfqws --dry-run:"
    if detect_nfqws; [[ -n "$NFQWS" ]]; then
        opt="$(build_generated_opt)"
        if validate_opt "$opt"; then
            ok "OK"
        else
            err "Ошибка параметров"
        fi
    else
        warn "nfqws не найден"
    fi
    pause
}

autotune_banner() {
    printf '   %s[1]%s Обычный (Flowseal/custom)         — быстро\n' "$C_CYAN" "$C_RESET"
    printf '   %s[2]%s Обычный + blockcheck quick       — среднее\n' "$C_CYAN" "$C_RESET"
    printf '   %s[3]%s Обычный + quick + force          — максимально\n' "$C_CYAN" "$C_RESET"
}

autotune_level_menu() {
    local -a domains=("$@")
    [[ ${#domains[@]} -gt 0 ]] || { warn "Нет доменов для перебора"; pause; return 1; }
    while :; do
        clear
        menu_title "Перебор стратегий"
        printf ' Домены: %s\n\n' "${#domains[@]}"
        autotune_banner
        menu_back
        choose
        case "$REPLY" in
            1) autotune_domains normal "${domains[@]}"; pause; return ;;
            2) autotune_domains quick "${domains[@]}"; pause; return ;;
            3|"") autotune_domains full "${domains[@]}"; pause; return ;;
            0|q|Q) return 0 ;;
            *) warn "Нет такого пункта"; sleep 0.4 ;;
        esac
    done
}

autotune_queued() {
    local mode="$1" selector="${2:-all}"
    local gid d restore
    local -a groups=() batch=() all_selected=()
    local -A selected=() seen=()

    if [[ "$selector" == "failed" ]]; then
        [[ -s "$DIAG_FAILED" ]] || { warn "Нет проблемных доменов. Сначала выполните диагностику."; return 1; }
        mapfile -t all_selected <"$DIAG_FAILED"
    else
        mapfile -t groups < <(ordered_bypass_groups)
        for gid in "${groups[@]}"; do
            [[ "$(group_field "$gid" 4)" == "1" ]] || continue
            while IFS= read -r d; do
                [[ -n "$d" && -z "${seen[$d]:-}" ]] || continue
                seen[$d]=1
                all_selected+=("$d")
            done < <(group_domains "$gid")
        done
        while IFS= read -r d; do
            [[ -n "$d" && -z "${seen[$d]:-}" ]] || continue
            seen[$d]=1
            all_selected+=("$d")
        done < <(route_domains)
    fi
    [[ ${#all_selected[@]} -gt 0 ]] || { warn "Нет доменов для перебора"; return 1; }
    for d in "${all_selected[@]}"; do selected[$d]=1; done

    restore="${AUTOTUNE_ASSUME_YES:-0}"
    if [[ "$restore" != "1" ]]; then
        confirm "Перебрать ${#all_selected[@]} домен(ов) по очереди списков? Сервис будет перезапускаться." N || return 1
    fi
    export AUTOTUNE_ASSUME_YES=1

    mapfile -t groups < <(ordered_bypass_groups)
    for gid in "${groups[@]}"; do
        [[ "$(group_field "$gid" 4)" == "1" ]] || continue
        batch=()
        while IFS= read -r d; do
            [[ -n "$d" && -n "${selected[$d]:-}" ]] && batch+=("$d")
        done < <(group_domains "$gid")
        [[ ${#batch[@]} -gt 0 ]] || continue
        info "Очередь: список '$(group_field "$gid" 2)' — ${#batch[@]} домен(ов)"
        autotune_domains "$mode" "${batch[@]}" || warn "Список '$(group_field "$gid" 2)': перебор завершился с ошибкой"
        for d in "${batch[@]}"; do unset 'selected[$d]'; done
    done

    batch=()
    for d in "${all_selected[@]}"; do
        [[ -n "${selected[$d]:-}" ]] && batch+=("$d")
    done
    if [[ ${#batch[@]} -gt 0 ]]; then
        info "Очередь: без списка — ${#batch[@]} домен(ов)"
        autotune_domains "$mode" "${batch[@]}" || warn "Перебор доменов без списка завершился с ошибкой"
    fi

    [[ "$restore" == "1" ]] || unset AUTOTUNE_ASSUME_YES
    return 0
}

autotune_queue_level_menu() {
    local selector="$1" mode
    while :; do
        clear
        menu_title "Перебор по очереди списков"
        printf ' Домены: %s\n\n' "$([[ "$selector" == "failed" ]] && printf 'проблемные' || printf 'все')"
        autotune_banner
        menu_back
        choose
        case "$REPLY" in
            1) mode=normal ;;
            2) mode=quick ;;
            3|"") mode=full ;;
            0|q|Q) return 0 ;;
            *) warn "Нет такого пункта"; sleep 0.4; continue ;;
        esac
        autotune_queued "$mode" "$selector"
        pause
        return 0
    done
}

autotune_menu() {
    local domains d
    local -a list=()
    clear
    menu_title "Подбор стратегий"
    printf ' Домены через пробел или запятую\n\n'
    printf 'Домены: '
    read -r domains
    domains="${domains//,/ }"
    for d in $domains; do
        list+=("$d")
    done
    [[ ${#list[@]} -gt 0 ]] || { err "Домены не заданы"; pause; return 1; }
    autotune_level_menu "${list[@]}"
}

main_menu() {
    local our our_c orig orig_c
    ensure_layout
    load_settings
    check_prerequisites || true
    while :; do
        clear
        our="остановлен"
        orig="остановлен"
        our_service_active && our="активен"
        original_active && orig="активен"
        our_c="$C_YELLOW"; [[ "$our" == "активен" ]] && our_c="$C_GREEN"
        orig_c="$C_YELLOW"; [[ "$orig" == "активен" ]] && orig_c="$C_GREEN"

        printf '%s%s%s %s%s%s\n' "$C_BOLD$C_CYAN" " zapret-adaptive-linux" "$C_RESET" \
            "$C_DIM" "$(date '+%d.%m.%Y %H:%M')" "$C_RESET"
        printf '%s\n' "──────────────────────────────────────────────────────────────"
        printf ' %sПроект:%s %s\n' "$C_BOLD" "$C_RESET" "$PROJECT_DIR"
        printf ' %sДоменов:%s %s   %sКандидатов:%s %s   %sИсключений:%s %s\n' \
            "$C_BOLD" "$C_RESET" "$(route_count)" \
            "$C_BOLD" "$C_RESET" "$(wc -l <"$CANDIDATES" 2>/dev/null | tr -d ' ')" \
            "$C_BOLD" "$C_RESET" "$(wc -l <"$BLACKLIST_ACTIVE" 2>/dev/null | tr -d ' ')"
        printf ' %snfqws:%s %s\n' "$C_BOLD" "$C_RESET" "${NFQWS:-не найден}"
        printf ' %sСервис:%s adaptive %s%s%s   оригинальный %s%s%s\n' \
            "$C_BOLD" "$C_RESET" "$our_c" "$our" "$C_RESET" "$orig_c" "$orig" "$C_RESET"
        printf '%s\n' "──────────────────────────────────────────────────────────────"

        menu_section "Диагностика"
        menu_item 1 "Домены: без zapret / с zapret"
        menu_section "Настройка"
        menu_item 2 "Подбор стратегий"
        menu_item 3 "Домены и стратегии"
        menu_item 4 "Списки доменов (обход/исключения)"
        menu_section "Автоматизация"
        menu_item 5 "Авто-zapret"
        menu_section "Сервис"
        menu_item 6 "Управление сервисом"
        menu_item 7 "Настройки"
        menu_section "Обслуживание"
        menu_item 8 "Обновление, зависимости, статус"
        menu_back exit
        choose
        case "$REPLY" in
            1) diagnostics_menu ;;
            2) autotune_menu ;;
            3) domains_menu ;;
            4) groups_menu ;;
            5) auto_menu ;;
            6) service_menu ;;
            7) settings_menu ;;
            8) maintenance_menu ;;
            0|q|Q) return 0 ;;
            "") continue ;;
            *) warn "Нет такого пункта"; sleep 0.4 ;;
        esac
    done
}

check_prerequisites() {
    is_linux=1
    [[ "$(uname -s)" == Linux ]] || is_linux=0
    if [[ "$is_linux" != "1" ]]; then
        err "Поддерживается только Linux."
        return 1
    fi
    if [[ ! -x "$INIT_SCRIPT" ]]; then
        err "Не найден init script: $INIT_SCRIPT"
        return 1
    fi
    if [[ ! -x "$BLOCKCHECK" ]]; then
        warn "blockcheck.sh не исполняемый. Исправляю."
        chmod +x "$BLOCKCHECK" 2>/dev/null || true
    fi
    if is_systemd; then
        SYSTEMD_OK=1
    else
        SYSTEMD_OK=0
    fi
    detect_nfqws
    return 0
}

should_skip_root() {
    case "${1:-}" in
        --help|-h|help|version|--version) return 0 ;;
    esac
    return 1
}

main() {
    if should_skip_root "$@"; then
        case "${1:-}" in
            version|--version) log "zapret-menu.sh"; exit 0 ;;
            *) usage; exit 0 ;;
        esac
    fi
    require_root "$@"
    ensure_layout
    case "${1:-}" in
        autotune-auto) ;;
        *) acquire_lock ;;
    esac
    load_settings
    check_prerequisites || exit 1
    detect_nfqws
    case "${1:-}" in
        status) show_status ;;
        routes) show_routes_table ;;
        apply) apply_managed_config ;;
        diagnose) run_diagnostics ;;
        autotune-auto) autotune_auto ;;
        autotune)
            shift
            if [[ $# -eq 0 ]]; then
                autotune_menu
            else
                autotune_domains full "$@"
            fi
            ;;
        update) update_from_fork ;;
        deps) deps_menu ;;
        service)
            shift
            case "${1:-status}" in
                status) show_service_status ;;
                start) start_our_service ;;
                stop) stop_our_service ;;
                restart) restart_our_service ;;
                install) install_unit_only ;;
                *) err "Неизвестная команда service: ${1:-}"; exit 1 ;;
            esac
            ;;
        "") main_menu ;;
        *) err "Неизвестная команда: $1"; usage; exit 1 ;;
    esac
}

main "$@"
