#!/bin/bash

# Создаем нужные папки
mkdir -p PASSPORT/log PASSPORT/tmp

# 1. Собираем сырые данные
date > PASSPORT/tmp/date.tmp
hostname > PASSPORT/tmp/hostname.tmp
whoami > PASSPORT/tmp/whoami.tmp
who > PASSPORT/tmp/who.tmp
pwd > PASSPORT/tmp/pwd.tmp
ls -la > PASSPORT/tmp/ls.tmp

# 2. Формируем отчет
echo "=== Информация о хосте ===" > PASSPORT/passport.txt
cat PASSPORT/tmp/hostname.tmp >> PASSPORT/passport.txt

echo "=== Дата формирования ===" >> PASSPORT/passport.txt
cat PASSPORT/tmp/date.tmp >> PASSPORT/passport.txt

echo "=== Пользователь ===" >> PASSPORT/passport.txt
cat PASSPORT/tmp/whoami.tmp >> PASSPORT/passport.txt

echo "=== Текущий каталог и файлы ===" >> PASSPORT/passport.txt
cat PASSPORT/tmp/pwd.tmp >> PASSPORT/passport.txt
cat PASSPORT/tmp/ls.tmp >> PASSPORT/passport.txt

# 3. Логируем запуск
echo "Скрипт был запущен: $(date)" >> PASSPORT/log/report.log

# Удаляем временные файлы
find PASSPORT -name "*.tmp" -delete

