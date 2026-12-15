#!/bin/bash
# ============================================
# Удаление TRASSIR Monitor — полный откат установки
# ============================================
# Убирает всё, что сделали install-trassir-monitor.sh и оба нотифайера:
# папку проекта (с БД), юниты trassir-monitor/tgbot/tgproxy/mailbot,
# сайт и drop-in nginx, logrotate, служебные команды и лаунчер.
# По data/.install_state (пишется при первой установке) возвращает
# систему к состоянию "до": сайт nginx по умолчанию, wait-online,
# кеш pip root и системные пакеты, которые поставил именно установщик
# (их можно оставить — спросим). Пакеты, стоявшие до установки,
# и всё, от чего зависят другие программы, не трогаются.
#
# Тот же файл ставится как /usr/local/bin/trassir-monitor-uninstall
# (install-trassir-monitor.sh вставляет его целиком при сборке, см.
# CLAUDE.md, "uninstaller sync") — правьте только этот файл.
#
# Ключи: --yes (без вопросов: удалить, данные не сохранять, пакеты удалить)
#        --keep-packages (системные пакеты оставить)
set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

INSTALL_DIR="/opt/trassir-monitor"
LOG_DIR="$INSTALL_DIR/logs"
STATE="$INSTALL_DIR/data/.install_state"
UNITS="trassir-monitor trassir-tgbot trassir-tgproxy trassir-mailbot"

ASSUME_YES=0
KEEP_PKGS=0
for a in "$@"; do
    case "$a" in
        --yes|-y) ASSUME_YES=1 ;;
        --keep-packages) KEEP_PKGS=1 ;;
    esac
done

[ -t 1 ] && [ -n "$TERM" ] && clear || true

echo -e "${RED}╔══════════════════════════════════════════════╗${NC}"
echo -e "${RED}║   Удаление TRASSIR Monitor (полный откат)    ║${NC}"
echo -e "${RED}╚══════════════════════════════════════════════╝${NC}"
echo ""

if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}❌ Запустите с правами root:${NC}"
    echo -e "   ${YELLOW}sudo bash uninstall-trassir-monitor.sh${NC}"
    exit 1
fi

# ============================================
# ОПРЕДЕЛЯЕМ ЧТО УСТАНОВЛЕНО — по ЛЮБОМУ следу
# ============================================
# Любой один найденный след — основание для полной чистки: шаги ниже
# терпимы к недостающим целям (rm -f, || true).
HAS=0
[ -d "$INSTALL_DIR" ] && HAS=1
for u in $UNITS; do
    [ -f "/etc/systemd/system/$u.service" ] && HAS=1
    systemctl list-unit-files 2>/dev/null | grep -q "^$u\.service" && HAS=1
done
for f in /etc/nginx/sites-available/trassir-monitor /etc/nginx/sites-enabled/trassir-monitor \
         /etc/logrotate.d/trassir-monitor /etc/systemd/system/nginx.service.d/restart-on-network.conf \
         /usr/local/bin/trassir-monitor-uninstall /usr/local/bin/trassir-monitor-set-password \
         /usr/local/bin/trassir-monitor; do
    [ -e "$f" ] && HAS=1
done
if [ $HAS -eq 0 ]; then
    echo -e "${YELLOW}⚠ TRASSIR Monitor не обнаружен — удалять нечего.${NC}"
    exit 0
fi

# Исходное состояние системы (до установки)
PKGS_ADDED=""; NGINX_DEFAULT_WAS_ENABLED=""; WAITONLINE_WAS_DISABLED=""
PIP_CACHE_EXISTED=""; ROOT_CACHE_EXISTED=""; VARWWW_EXISTED=""
HAVE_STATE=0
if [ -f "$STATE" ]; then
    # только известные переменные, файл не исполняем
    while IFS='=' read -r k v; do
        v="${v%\"}"; v="${v#\"}"
        case "$k" in
            PKGS_ADDED|NGINX_DEFAULT_WAS_ENABLED|WAITONLINE_WAS_DISABLED|PIP_CACHE_EXISTED|ROOT_CACHE_EXISTED|VARWWW_EXISTED)
                printf -v "$k" '%s' "$v" ;;
        esac
    done < <(grep -E '^[A-Z_]+=' "$STATE")
    HAVE_STATE=1
fi
# только реально стоящие сейчас пакеты
PKGS_NOW=""
for p in $PKGS_ADDED; do dpkg -s "$p" >/dev/null 2>&1 && PKGS_NOW="$PKGS_NOW $p"; done
PKGS_NOW="${PKGS_NOW# }"
# список пакетов до установки — копия вне папки проекта (её сотрём раньше)
PKGS_BEFORE_SAVED=$(mktemp)
[ -f "$INSTALL_DIR/data/.pkgs_before" ] && sort -u "$INSTALL_DIR/data/.pkgs_before" > "$PKGS_BEFORE_SAVED"
trap 'rm -f "$PKGS_BEFORE_SAVED"' EXIT

echo "Будет удалено:"
echo "  • $INSTALL_DIR (папка проекта целиком, включая базу данных)"
echo "  • юниты systemd: $UNITS"
echo "  • сайт nginx trassir-monitor и drop-in nginx.service.d/restart-on-network.conf"
echo "  • /etc/logrotate.d/trassir-monitor"
echo "  • команды trassir-monitor, trassir-monitor-uninstall, trassir-monitor-set-password"
if [ $HAVE_STATE -eq 1 ]; then
    echo "  • возврат к состоянию до установки: сайт nginx по умолчанию, wait-online, кеш pip"
    [ -n "$PKGS_NOW" ] && echo "  • системные пакеты, поставленные установщиком (спросим): $PKGS_NOW"
else
    echo -e "  ${YELLOW}• нет записи о состоянии до установки (старая версия установщика):${NC}"
    echo "    системные пакеты, wait-online и кеш pip не трогаем — неизвестно, чьи они"
fi
echo ""

# ============================================
# СОХРАНИТЬ ДАННЫЕ? / ПОДТВЕРЖДЕНИЕ
# ============================================
SAVE_DATA=n
[ $ASSUME_YES -eq 0 ] && read -p "Сохранить базу данных и логи перед удалением? (y/N): " SAVE_DATA
if [[ $SAVE_DATA =~ ^[Yy]$ ]]; then
    BACKUP_DIR="/root/trassir-monitor-backup-$(date +%Y%m%d_%H%M%S)"
    mkdir -p "$BACKUP_DIR"
    [ -d "$INSTALL_DIR/data" ] && cp -r "$INSTALL_DIR/data" "$BACKUP_DIR/" 2>/dev/null && echo "  ✓ data/ сохранена"
    [ -d "$LOG_DIR" ] && cp -r "$LOG_DIR" "$BACKUP_DIR/" 2>/dev/null && echo "  ✓ logs/ сохранены"
    for c in config.ini config_tgproxy.ini; do
        [ -f "$INSTALL_DIR/$c" ] && cp "$INSTALL_DIR/$c" "$BACKUP_DIR/" && echo "  ✓ $c сохранён"
    done
    echo -e "  ${GREEN}Бэкап: $BACKUP_DIR${NC}"
fi

if [ $ASSUME_YES -eq 0 ]; then
    echo ""
    echo -e "${YELLOW}Для подтверждения введите DELETE заглавными буквами:${NC}"
    read -p "> " CONFIRM
    [ "$CONFIRM" != "DELETE" ] && { echo -e "${GREEN}Отмена удаления.${NC}"; exit 0; }
fi

PURGE=n
if [ -n "$PKGS_NOW" ] && [ $KEEP_PKGS -eq 0 ]; then
    PURGE=y
    if [ $ASSUME_YES -eq 0 ]; then
        echo ""
        echo "Установщик поставил пакеты: $PKGS_NOW"
        echo "(удаляются только те, от которых не зависят другие программы)"
        read -p "Удалить их? (Y/n): " PURGE
        [[ $PURGE =~ ^[Nn]$ ]] && PURGE=n || PURGE=y
    fi
fi
echo ""
set +e

# ============================================
# СЕРВИСЫ
# ============================================
echo -e "${YELLOW}Остановка сервисов...${NC}"
for u in $UNITS; do
    systemctl stop "$u" 2>/dev/null
    systemctl disable "$u" 2>/dev/null
    rm -f "/etc/systemd/system/$u.service" "/etc/systemd/system/multi-user.target.wants/$u.service"
done
systemctl daemon-reload
for u in $UNITS; do systemctl reset-failed "$u" 2>/dev/null; done
echo "  ✓ юниты удалены"

# ============================================
# NGINX
# ============================================
echo -e "${YELLOW}Nginx...${NC}"
rm -f /etc/nginx/sites-enabled/trassir-monitor /etc/nginx/sites-available/trassir-monitor
rm -f /etc/systemd/system/nginx.service.d/restart-on-network.conf
rmdir /etc/systemd/system/nginx.service.d 2>/dev/null
# сайт по умолчанию был включён до установки (или nginx ставили мы)
RESTORE_DEFAULT=0
[ "$NGINX_DEFAULT_WAS_ENABLED" = "1" ] && RESTORE_DEFAULT=1
# без записи состояния: стоковый nginx Debian — default включён, если других сайтов нет
[ $HAVE_STATE -eq 0 ] && [ -z "$(ls -A /etc/nginx/sites-enabled 2>/dev/null)" ] && RESTORE_DEFAULT=1
if [ $RESTORE_DEFAULT -eq 1 ] && [ -f /etc/nginx/sites-available/default ] && [ ! -e /etc/nginx/sites-enabled/default ]; then
    ln -s /etc/nginx/sites-available/default /etc/nginx/sites-enabled/default && echo "  ✓ сайт nginx по умолчанию снова включён"
fi
systemctl daemon-reload
if systemctl is-active --quiet nginx 2>/dev/null; then
    systemctl restart nginx 2>/dev/null || /usr/sbin/nginx -s reload 2>/dev/null
fi
echo "  ✓ конфиги nginx удалены"

# ============================================
# ФАЙЛЫ
# ============================================
echo -e "${YELLOW}Удаление файлов...${NC}"
rm -f /etc/logrotate.d/trassir-monitor
rm -rf "$INSTALL_DIR"
rm -f /usr/local/bin/trassir-monitor-set-password /usr/local/bin/trassir-monitor
echo "  ✓ $INSTALL_DIR, logrotate, команды удалены"

# ============================================
# СОСТОЯНИЕ "ДО УСТАНОВКИ"
# ============================================
if [ $HAVE_STATE -eq 1 ]; then
    for wo in $WAITONLINE_WAS_DISABLED; do
        systemctl is-enabled --quiet "$wo" 2>/dev/null && systemctl disable "$wo" >/dev/null 2>&1 && echo "  ✓ $wo снова выключен"
    done
    if [ "$PIP_CACHE_EXISTED" = "0" ]; then
        rm -rf /root/.cache/pip && echo "  ✓ кеш pip удалён"
        [ "$ROOT_CACHE_EXISTED" = "0" ] && rmdir /root/.cache 2>/dev/null
    fi
fi

# ============================================
# ПАКЕТЫ
# ============================================
if [ "$PURGE" = "y" ]; then
    echo -e "${YELLOW}Удаление системных пакетов установщика...${NC}"
    # Помечаем "наши" пакеты как автоматические и удаляем только то, что
    # после этого стало ненужным (минус то, что было лишним ещё до нас):
    # пакет, от которого зависит что-то чужое, autoremove не отдаст.
    AR='-o APT::AutoRemove::RecommendsImportant=false -o APT::AutoRemove::SuggestsImportant=false'
    apt-mark auto $PKGS_NOW >/dev/null 2>&1
    after=$(apt-get -s $AR autoremove 2>/dev/null | awk '/^Remv/{print $2}' | sort)
    if [ -s "$PKGS_BEFORE_SAVED" ]; then
        # только пакеты, которых не было до установки
        drop=$(comm -13 "$PKGS_BEFORE_SAVED" <(echo "$after") | tr '\n' ' ')
    else
        drop="$PKGS_NOW"
    fi
    if [ -n "${drop// }" ]; then
        DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq $drop >/dev/null 2>&1 \
            && echo "  ✓ удалено пакетов: $(echo $drop | wc -w)" \
            || echo -e "  ${YELLOW}⚠ apt-get purge завершился с ошибкой${NC}"
    fi
    kept=""
    for p in $PKGS_NOW; do dpkg -s "$p" >/dev/null 2>&1 && kept="$kept $p"; done
    [ -n "$kept" ] && echo "  • оставлены (нужны другим программам):$kept"
    # nginx при установке кладёт /var/www/html/index.nginx-debian.html (не из пакета)
    if ! dpkg -s nginx >/dev/null 2>&1 && [ "$VARWWW_EXISTED" = "0" ]; then
        rm -f /var/www/html/index.nginx-debian.html
        rmdir /var/www/html /var/www 2>/dev/null
    fi
    # конфиги, оставшиеся от ранее удалённых "наших" пакетов
    rc=$(dpkg -l 2>/dev/null | awk '/^rc/{print $2}' | grep -x -F -f <(echo "$drop" | tr ' ' '\n' | grep .) 2>/dev/null)
    [ -n "$rc" ] && dpkg --purge $rc >/dev/null 2>&1
fi

rm -f /usr/local/bin/trassir-monitor-uninstall

echo ""
echo -e "${GREEN}╔══════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║   TRASSIR Monitor удалён.                    ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════════╝${NC}"
echo "  Записи в журнале systemd (journalctl) остаются до его обычной ротации."
echo ""
exit 0
