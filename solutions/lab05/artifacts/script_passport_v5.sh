#!/bin/bash
# ПР 5. Сбор данных, формирование отчёта, журнал запусков.
set -euo pipefail
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077
die() { echo "Ошибка: $*" >&2; exit 1; }
usage() { echo "Использование: $0 [путь к отчёту] (по умолчанию PASSPORT/inventory.txt)"; }
check_tool() { command -v "$1" >/dev/null || die "Нужна команда $1. Установите пакет $2."; }
check_privileges() {
    admin=()
    mode=root
    if (( EUID != 0 )); then
        id -nG | grep -qw sudo || die 'Нужны root или членство в группе sudo.'
        check_tool sudo sudo
        sudo -v && sudo -n true || die 'Не удалось подтвердить права sudo.'
        admin=(sudo -n)
        mode=sudo
    fi
}
cleanup() { [[ -z $tmp ]] || rm -rf -- "$tmp"; }
write_section() {
    echo
    echo "=== $1 ==="
    shift
    for part in "$@"; do
        if [[ -s $tmp/$part.tmp ]]; then cat "$tmp/$part.tmp"; else echo 'нет данных'; fi
    done
}
log_run() {
    printf '%s v5 user=%s mode=%s report=%s\n' "$(date -Is)" "$(whoami)" "$mode" "$out" >> PASSPORT/log/report.log
}
last_login() {
    if command -v lastlog2 >/dev/null; then
        lastlog2 -u "$1" 2>/dev/null | awk 'NR==2 && !/Never logged in/ {print substr($0,70)}' || :
    fi
}
collect_users() {
    while IFS=: read -r name _ uid _; do
        [[ $name == root || ( $uid -ge 1000 && $name != nobody ) ]] || continue
        login=$(last_login "$name")
        change=$("${admin[@]}" chage -l "$name" | awk -F' *:[ ]*' '/^Last password change/ {print $2}')
        printf '%s (UID %s) | %s | вход: %s | смена пароля: %s\n' "$name" "$uid" "$(id -nG "$name")" "${login:-нет данных}" "${change:-нет данных}"
    done < "$tmp/accounts.tmp"
}
collect_ssh() {
    "${admin[@]}" sshd -T > "$tmp/effective.tmp"
    # На стенде Include подключает только /etc/ssh/sshd_config.d/*.conf.
    "${admin[@]}" sh -c 'for f in /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf; do
        if test -f "$f"; then cat "$f"; echo; fi
    done' | awk '/^[[:space:]]*#/ {next} NF {print tolower($1)}' > "$tmp/options.tmp"
    while read -r param value; do
        case "$param" in
            port|permitrootlogin|logingracetime|maxauthtries|passwordauthentication|pubkeyauthentication)
                source='по умолчанию'
                if grep -Fxq "$param" "$tmp/options.tmp"; then source='задан явно'; fi
                echo "$param $value ($source)" ;;
        esac
    done < "$tmp/effective.tmp"
}
# lsblk -r экранирует пробелы. Читаем имена устройств отдельно от меток.
collect_disks() {
    local disk kind bytes ss n model part parent table uuid
    lsblk -e7 -nro PATH,TYPE > "$tmp/devices.tmp"
    printf 'Диск | Байт | Лог. сектор, Б | Лог. секторов | По 512 Б | Модель\n' > "$tmp/disks.tmp"
    printf 'Раздел | Диск | Размер | Таблица | PARTUUID\n' > "$tmp/partitions.tmp"
    while read -r disk kind; do
        [[ $kind == disk ]] || continue
        bytes=$("${admin[@]}" blockdev --getsize64 "$disk")
        ss=$("${admin[@]}" blockdev --getss "$disk")
        n=$("${admin[@]}" blockdev --getsz "$disk")
        model=$(lsblk -dno MODEL "$disk" | sed 's/ *$//')
        printf '%s | %s | %s | %s | %s | %s\n' "$disk" "$bytes" "$ss" "$((bytes / ss))" "$n" "${model:-—}" >> "$tmp/disks.tmp"
        table=$(lsblk -dnro PTTYPE "$disk")
        lsblk -nr -o PATH,TYPE "$disk" | awk '$2=="part" {print $1}' > "$tmp/children.tmp"
        if [[ ! -s $tmp/children.tmp ]]; then
            printf '— | %s | — | %s | —\n' "$disk" "${table:-—}" >> "$tmp/partitions.tmp"
        fi
    done < "$tmp/devices.tmp"
    while read -r part kind; do
        [[ $kind == part ]] || continue
        parent=$(lsblk -dnro PKNAME "$part")
        table=$(lsblk -dnro PTTYPE "/dev/$parent")
        uuid=$("${admin[@]}" blkid -s PARTUUID -o value "$part" || :)
        printf '%s | /dev/%s | %s | %s | %s\n' "$part" "$parent" "$(lsblk -dnro SIZE "$part")" "${table:-—}" "${uuid:-—}"
    done < "$tmp/devices.tmp" >> "$tmp/partitions.tmp"
}
collect_filesystems() {
    # Размер и занятость по statfs доступны только для смонтированных ФС.
    lsblk -e7 -P -o PATH,TYPE,SIZE,FSTYPE,UUID,LABEL,FSSIZE,FSUSED,FSUSE% |
        sed 's/=""/="—"/g' | awk '!seen[$0]++'
    echo
    df -hT -x tmpfs -x devtmpfs
}
collect_mounts() {
    local src target type opts missing=0
    findmnt -rn -o SOURCE,TARGET,FSTYPE,OPTIONS | awk '$1 ~ /^\/dev\//'
    echo 'Записи fstab без соответствующего монтирования (кроме swap):'
    findmnt --fstab --evaluate -rn -o SOURCE,TARGET,FSTYPE,OPTIONS > "$tmp/fstab.tmp" || :
    while read -r src target type opts; do
        [[ $type == swap || $target == none ]] && continue
        printf -v src '%b' "$src"
        printf -v target '%b' "$target"
        if ! findmnt -rn -S "$src" -M "$target" >/dev/null; then
            printf '%s -> %s (%s, %s)\n' "$src" "$target" "$type" "$opts"
            missing=1
        fi
    done < "$tmp/fstab.tmp"
    if (( ! missing )); then echo 'нет'; fi
}
collect_lvm() {
    local tool
    for tool in pvs vgs lvs; do
        if ! command -v "$tool" >/dev/null; then
            echo 'LVM не используется'
            return
        fi
    done
    "${admin[@]}" pvs --noheadings -o pv_name > "$tmp/pv.tmp" || die 'Не удалось прочитать список PV.'
    if ! grep -q '[^[:space:]]' "$tmp/pv.tmp"; then
        echo 'LVM не используется'
        return
    fi
    "${admin[@]}" pvs --separator ' | ' -o pv_name,pv_uuid,vg_name,pv_size,pv_free
    "${admin[@]}" vgs --separator ' | ' -o vg_name,pv_count,lv_count,vg_size,vg_free,vg_extent_size
    "${admin[@]}" lvs -a --separator ' | ' -o vg_name,lv_name,lv_size,segtype,lv_attr,copy_percent,devices
}

collect_docker() {
    local state
    if ! command -v docker >/dev/null; then
        echo 'Docker не установлен'
        return 0
    fi
    check_tool systemctl systemd
    state=$(systemctl is-active docker || :)
    if [[ $state != active ]]; then
        echo 'Docker установлен, служба не запущена'
        return 0
    fi
    echo "Служба docker: $state"
    "${admin[@]}" docker version --format 'Клиент: {{.Client.Version}} | Сервер: {{.Server.Version}}'
    echo 'Репозиторий | Тег | ID | Размер'
    "${admin[@]}" docker images --format '{{.Repository}} | {{.Tag}} | {{.ID}} | {{.Size}}'
    "${admin[@]}" docker ps --format '{{.ID}} | {{.Names}} | {{.Image}} | {{.Status}} | {{.Ports}}' > "$tmp/containers.tmp"
    if [[ -s $tmp/containers.tmp ]]; then
        echo 'ID | Имя | Образ | Статус | Порты'
        cat "$tmp/containers.tmp"
    else
        echo 'Запущенных контейнеров нет'
    fi
}

case ${1-} in -h|--help) usage; exit 0;; esac
(( $# <= 1 )) || die 'Ожидается один путь или -h.'
out=${1:-PASSPORT/inventory.txt}
check_privileges
for pair in 'lscpu util-linux' 'dmidecode dmidecode' 'lspci pciutils' 'free procps' 'ps procps' 'sshd openssh-server' 'chage passwd' 'getent libc-bin' 'lsblk util-linux' 'blockdev util-linux' 'findmnt util-linux' 'blkid util-linux' 'df coreutils'; do
    check_tool $pair
done
mkdir -p PASSPORT/log PASSPORT/tmp "$(dirname -- "$out")"
tmp=$(mktemp -d PASSPORT/tmp/run.XXXXXXXX)
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# Этап 1. Данные хоста и оборудования из предыдущей версии
whoami > "$tmp/whoami.tmp"
date > "$tmp/date.tmp"
pwd > "$tmp/where.tmp"
uname -a > "$tmp/uname.tmp"
cat /etc/os-release > "$tmp/os.tmp"
lscpu > "$tmp/lscpu.tmp"
grep -E '^(Architecture|Vendor ID|Model name|BIOS Model name|CPU .*MHz):' "$tmp/lscpu.tmp" > "$tmp/cpu.tmp" || :
echo "Логических ядер: $(nproc)" >> "$tmp/cpu.tmp"
grep -i cache "$tmp/lscpu.tmp" > "$tmp/cache.tmp" || :
free -h > "$tmp/ram.tmp"
"${admin[@]}" dmidecode -t baseboard > "$tmp/board.tmp"
"${admin[@]}" dmidecode -t bios > "$tmp/bios.tmp"
lspci > "$tmp/pci.tmp"

# Новые проверки. Хеши паролей в отчёт и временные файлы не попадают.
getent passwd > "$tmp/accounts.tmp"
collect_users > "$tmp/users.tmp"
collect_ssh > "$tmp/ssh.tmp"
ps -eo pid,ppid,user,%mem,comm --sort=-rss | sed -n '1,6p' > "$tmp/top.tmp"
{
    "${admin[@]}" awk -F: '$2=="" {print "Пустой пароль:", $1}' /etc/shadow
    awk -F: '$3==0 && $1!="root" {print "UID 0:", $1}' "$tmp/accounts.tmp"
} > "$tmp/warnings.tmp"
[[ -s $tmp/warnings.tmp ]] || echo 'Пустых паролей и дополнительных UID 0 нет.' > "$tmp/warnings.tmp"
find /usr/bin /usr/sbin -type f -perm -4000 -print | sort > "$tmp/suid.tmp"

collect_disks
collect_filesystems > "$tmp/filesystems.tmp"
collect_mounts > "$tmp/mounts.tmp"
collect_lvm > "$tmp/lvm.tmp"
collect_docker > "$tmp/docker.tmp"

# Этап 2. Сборка инвентаризации
{
    echo "Инвентаризация v5 | режим: $mode | пользователь: $(cat "$tmp/whoami.tmp")"
    write_section 'Дата и рабочий каталог' date where
    write_section 'Ядро и разрядность' uname
    write_section 'Версия ОС' os
    write_section 'Процессор' cpu
    write_section 'Кэш' cache
    write_section 'Память' ram
    write_section 'Материнская плата' board
    write_section 'BIOS' bios
    write_section 'Устройства PCI' pci
    write_section 'Пользователи' users
    write_section 'Параметры sshd' ssh
    write_section 'Топ-5 процессов по памяти' top
    write_section 'Подозрительные учётные записи' warnings
    write_section 'Файлы с suid' suid
    write_section 'Диски' disks
    write_section 'Разделы' partitions
    write_section 'Файловые системы' filesystems
    write_section 'Точки монтирования' mounts
    write_section 'LVM' lvm
    write_section 'Docker' docker
} > "$tmp/inventory"
mv -T -- "$tmp/inventory" "$out"
# Этап 3. Логирование успешного запуска
log_run
echo "Готово: $out ($mode)"
