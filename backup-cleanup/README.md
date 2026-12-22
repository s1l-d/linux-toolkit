# backup-cleanup

Ежемесячная ротация SQL-бэкапов (`.bak` / `.trn`) на двух NAS с Ubuntu-VM, systemd-таймерами и метриками в Zabbix. Замена Windows-батников.

## Что делает
- 1-го числа **03:00** (QNAP, `/mnt/sqlbackup`) и **03:30** (ASUSTOR, `/mnt/newnas`), часовой пояс `Asia/Yekaterinburg`
- В каждом завершённом месяце оставляет **все файлы за самый поздний день, за который есть бэкапы**; остальные дни месяца удаляет
- Не трогает файлы старше минимальной даты (поле 3 конфига) и текущий/будущие месяцы
- После боевого прогона шлёт в Zabbix: `deleted`, `kept`, `errors`, `lastrun` по каждой базе

## Состав
| Файл | Назначение |
|---|---|
| `backup_cleanup.sh` | скрипт очистки (по умолчанию ТЕСТ; `--apply` = боевой) |
| `backup_cleanup.conf.example` | конфиг QNAP: `папка|префикс|YYYY-MM` |
| `backup_cleanup_newnas.conf.example` | конфиг ASUSTOR |
| `cifs-sqlbackup.example` | шаблон креденшелов (пароль НЕ хранится в репо) |
| `systemd/backup-cleanup.service/.timer` | юниты QNAP |
| `systemd/backup-cleanup-newnas.service/.timer` | юниты ASUSTOR |

## Требования
Ubuntu 22.04+; пакеты `cifs-utils`, `smbclient`, `zabbix-sender`; пользователь `backup_linux` на обоих NAS (QNAP: IP VM в whitelist; ASUSTOR: ACL на подпапках); узел Zabbix `ubuntu-backup-vm` с 8 trapper-элементами `backup.cleanup.*[sqlbackup|newnas]`.

## Установка / восстановление VM
1. `sudo apt install cifs-utils smbclient zabbix-sender`
2. `sudo cp cifs-sqlbackup.example /etc/cifs-sqlbackup`, вписать пароль, `sudo chmod 600 /etc/cifs-sqlbackup`
3. `sudo mkdir -p /mnt/sqlbackup /mnt/newnas`; в `/etc/fstab`:
   ```
   //192.168.50.4/Server/sqlbackup /mnt/sqlbackup cifs credentials=/etc/cifs-sqlbackup,vers=3.0,iocharset=utf8,uid=1000,gid=1000,_netdev,nofail 0 0
   //192.168.50.88/SQL /mnt/newnas cifs credentials=/etc/cifs-sqlbackup,vers=3.0,iocharset=utf8,uid=1000,gid=1000,_netdev,nofail 0 0
   ```
4. `sudo mount -a`
5. `cp backup_cleanup.sh ~/ && chmod +x ~/backup_cleanup.sh`; конфиги из `.example` в `~/backup_cleanup.conf` и `~/backup_cleanup_newnas.conf`
6. `sudo cp systemd/* /etc/systemd/system/ && sudo systemctl daemon-reload && sudo systemctl enable --now backup-cleanup.timer backup-cleanup-newnas.timer`
7. В Zabbix создать узел/элементы/триггеры (ключи и выражения — в Obsidian `02 Backup Cleanup - Шпаргалка`)
8. Тест: `~/backup_cleanup.sh` (dry), затем `--apply`

## Эксплуатация
```bash
systemctl list-timers 'backup-cleanup*'
tail -f ~/backup_cleanup.log
journalctl -u backup-cleanup-newnas.service -n 20
~/backup_cleanup.sh                                   # dry QNAP
~/backup_cleanup.sh --base /mnt/newnas --config ~/backup_cleanup_newnas.conf   # dry ASUSTOR
# + --apply = боевой; --only FOLDER = одна папка
```
Новая папка = строка `папка|префикс|YYYY-MM` в конфиг. Смена границы = поле 3.

## Мониторинг
Триггеры: `errors>0` (High), `nodata(lastrun,35d)=1` (Average). График: `Cleanup: deleted files`.

## Документация
Obsidian: папка «Бэкапы» (00–05), корень `ОГЛК`; передача дел — `05 Backup Cleanup - Handover`.