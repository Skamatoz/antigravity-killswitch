# CLAUDE.md

Гайд для ИИ-ассистентов (Claude Code, Antigravity, Codex и др.), работающих с этим репозиторием.

## Что это за проект

**AGSwitch** — «google-only kill switch» для macOS (pf) и Windows (Windows Firewall/WFP).
Гарантия: пакеты к IP-диапазонам Google никогда не уходят с машины напрямую — только через
VPN-туннель. Всё негугловое не затрагивается вообще. Это репозиторий **скриптов и документации**,
без сборки, без зависимостей, без телеметрии.

Публичный репозиторий → **любой коммит может прочитать кто угодно**.

## 🚨 Золотые правила

1. **НИКОГДА не коммитить личные данные:**
   - реальные IP VPN-серверов (адресов нод, из `servers.txt` и подобных);
   - домашние пути с именем пользователя (`/Users/<имя>`, `C:\Users\<имя>`) — только
     runtime-резолв: `$HOME`, `$(dirname "$0")`, `$PSScriptRoot`, `$env:ProgramData`;
   - персональные метки сервисов вида `llc.<имя>.*` — публичные метки: `com.agswitch.*` / `AGSwitch-*`;
   - логи (`*.log`), `servers.txt`, `ru_table.txt` — в `.gitignore`.
   Перед пушем: `git grep -iE '<имя_пользователя>|((25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])'` — не должно находиться ничего личного.
2. **Инвариант продукта:** фаервол-слой обязан быть fail-closed для Google и обязан НЕ
   трогать негугловый трафик. Самотест с автооткатом («обе проверки мертвы → откат»)
   — обязательное поведение, не удалять и не ослаблять.
3. **macOS-скрипты:** bash, только тулзы, входящие в поставку macOS
   (`pfctl`, `tcpdump`, `ifconfig`, `dig`, `nc`, `curl`, `python3`). Заголовок
   `set -uo pipefail` (без `-e` в интерактивных скриптах с осмысленными fallback'ами).
   Скрипты и установщики — идемпотентны (повторный запуск безопасен).
4. **Windows-скрипты:** PowerShell **5.1-совместимые** (нет `&&`/`||`/`??`, нет
   `utf8NoBOM`, `Invoke-WebRequest` только с `-UseBasicParsing`), `#Requires -RunAsAdministrator`
   где нужен root-эквивалент, `#Requires -Version 5.1` везде.
5. **Документация** — русский язык основной, английский — краткое резюме. Тон фактический,
   без маркетинга. Стиль README/CLAUDE.md сохранять.
6. `data/google_table.txt` — сгенерированный снапшот публичных данных Google; коммитить можно
   и нужно (fallback для офлайн-установки). Регенерация: `sudo macos/agswitch.sh update` или
   `windows\agswitch.ps1 update`.

## Структура

```
install.sh / uninstall.sh   установщики macOS (запуск с sudo; создают ~/agswitch, LaunchDaemons, алиасы)
macos/agswitch.sh           on [keep] | off | status | update | refresh; строит pf-анкор,
                            самотест (автооткат в интерактиве, report-only в демонах)
macos/agupdate.sh           таблица Google IP: goog.json + cloud.json + SPF + RADB → google_table.txt
macos/aglog.sh              живой лог: tcpdump по utun (VPN up) + pflog0 (PF-BLOCK), пишет blocks.log
windows/install.ps1         установщик Windows (админ; %ProgramData%\AGSwitch, задачи планировщика, профиль)
windows/uninstall.ps1       полный снос Windows-части
windows/agswitch.ps1        on | off | status | update | refresh; батч-правила WFP, самотест
windows/agupdate.ps1        таблица Google IP (те же 4 источника)
windows/aglog.ps1           хвост pfirewall.log (дропы) в реальном времени
data/google_table.txt       снапшот таблицы (~1300 префиксов v4+v6)
docs/ROUTING.md             настройка по-доменной маршрутизации в VPN-клиенте
```

## Runtime-артефакты на машинах пользователей (не в репо!)

- **macOS:** `~/agswitch/*` (скрипты, таблицы, логи), `/etc/pf.anchors/agswitch`,
  `/Library/LaunchDaemons/com.agswitch.update.plist` (ежедневно 07:05: update),
  `/Library/LaunchDaemons/com.agswitch.refresh.plist` (каждые 5 мин: refresh — пересборка
  анкора под текущие utun-интерфейсы без сети; само-лечит «Google мёртв после reboot»
  и смену Wi-Fi ↔ Ethernet ↔ VPN-туннель),
  `/Library/LaunchDaemons/com.agswitch.boot.plist` (RunAtLoad: `on keep` — самотест
  report-only, pf никогда не отключается при загрузке: сеть на старте ещё не поднята,
  откат тогда бы молча оставил мак без защиты на весь день), алиас-блок
  `# >>> agswitch >>>` в `~/.zshrc`.
- **Windows:** `%ProgramData%\AGSwitch\*`, задачи `AGSwitch-Update` (ежедневно 07:05) и
  `AGSwitch-Refresh` (каждые 15 мин — пересборка правил, если ON, под текущие адаптеры),
  правила фаервола с группой `AGSwitch`, функции-обёртки в PowerShell-профиле.

## Как устроен механизм блокировки

- **macOS (pf):** анкор `agswitch`: `table <gip>` из google_table.txt →
  `block drop out log to <gip>` → `pass out quick on { все utun* } keep state`.
  Порядок важен: в pf побеждает последнее совпавшее правило, поэтому pass на utun
  обязан стоять ПОСЛЕ блока и иметь `quick` — иначе блок убивает гугл-трафик и
  внутри туннеля (у TUN-клиентов типа sing-box/Hiddify весь трафик идёт через utun).
  Итог: через туннельные интерфейсы можно всё, напрямую к гугловым IP — дроп с логом.
  v3.1 надёжность: главный ruleset собирается **слиянием** с /etc/pf.conf (чужие
  анкоры/правила не затираются, если pf.conf валиден); перед любой загрузкой правил
  таблица валидируется (≥ 500 префиксов); таблица пишется атомарно (tmp + rename —
  crash посреди записи не оставит битую таблицу = fail-open); самотест проверяет
  нейтральный сайт по 4 URL и откатывается только если мертвы ВСЕ; демоны (boot/update)
  вызывают самотест в режиме `keep` — pf никогда не выключается без присмотра человека.
- **Windows (WFP):** у block-правил в Windows приоритет над allow, поэтому «разрешить
  через туннель» невозможно — вместо этого block-правила вешаются **на каждый адаптер,
  КРОМЕ VPN-туннеля**. Детекция туннеля: описания/имена адаптеров
  (`Wintun|TAP|TUN|WireGuard|OpenVPN|PacketTunnel|Xray|sing-box|v2ray`, имена с `tun|vpn`)
  + ручное переопределение `agswitch.config.json → vpnInterfaceNames`. Правила батчами
  по 150 подсетей на правило (`-RemoteAddress` принимает CIDR v4+v6).
- **Таблица IP:** 4 источника — `gstatic.com/ipranges/goog.json`,
  `gstatic.com/ipranges/cloud.json`, TXT `_netblocks{,2,3}.google.com`,
  RADB (`whois.radb.net:43`, `-i origin AS…`, все Google-овские AS).
- **Самотест:** после `on` — проверка Google (`AGS_GOOGLE_URL` / `googleCheckUrl`) и
  нейтрального URL (`AGS_CHECK_URL` / `fallbackCheckUrl`). Мертвы ОБА → откат
  (`pfctl -d` / удаление правил), код возврата 1. Если Google недоступен, а остальное
  живо — это штатный режим «VPN выключен», блок остаётся.

## Как проверять изменения

macOS (на реальном маке):
```bash
bash -n macos/agswitch.sh macos/agupdate.sh macos/aglog.sh install.sh uninstall.sh
shellcheck macos/*.sh install.sh uninstall.sh   # если установлен
sudo ./macos/agswitch.sh status                  # OFF до установки
sudo ./install.sh                                # потом ags, aglog 10, agsoff
curl -m 5 https://www.google.com   # при agson и выключенном VPN — должен виснуть
curl -m 5 https://ya.ru            # должен работать
```

Windows (на реальной машине, админ):
```powershell
powershell -NoProfile -File windows\agswitch.ps1 status
powershell -ExecutionPolicy Bypass -File windows\install.ps1   # потом ags, aglog, agsoff
```

Проверки на обеих платформах: `on → status = ON → VPN выкл → Google мёртв, остальное
живо → agsoff → всё вернулось → uninstall → следов не осталось`.

## Внесение изменений — чеклист

1. Правки в `macos/` и/или `windows/` — синхронно держать логику обеих платформ
   (команды, самотест, источники таблицы, имена статусов).
2. Синтакс-чек обеих затронутых сторон (см. выше).
3. Если меняется поведение установки/удаления — проверить идемпотентность (повторный запуск).
4. Обновить README.md/CLAUDE.md, если изменились команды, пути, задачи, поведение.
5. `git grep` на предмет личных данных (правило №1).
6. Коммит, пуш. **Версионирование — правило владельца repo:** минорная обнова (фиксы,
   мелкие фичи, доки) — меняем **второе число** (`v3.1` → `v3.2`); крупная (смена механизма
   блокировки, breaking changes, новая платформа) — **первое число** (`v3` → `v4`).
   «Релиз» = тег `vX.Y` + GitHub Release с описанием; юзеры обновляются `git pull` +
   повторный запуск установщика (он идемпотентен и перезаливает скрипты/задачи).

## Известные ограничения (не «починить» без осознанного решения)

- **macOS 26+: NE flow diversion.** PacketTunnelProvider перехватывает потоки приложений
  на уровне сокетов, поэтому пока туннель поднят, pf не видит эти потоки вовсе
  (счётчики block-правила не растут), а pflog0 может не существовать — `aglog` молчит.
  Это норма, а не дыра: роль pf — строго туннель-даун. Проверено на живой машине
  (macOS 26.6, Incy): при убитом туннеле `Packets` в `pfctl -a agswitch -sr -v` растёт,
  curl к Google виснет, негугловый трафик жив.

- **Windows-версия не тестировалась на живой машине** (только синтаксис в CI на
  windows-latest). Реальная установка может выявить нюансы: автодетект VPN-адаптера,
  права на pfirewall.log, поведение задач планировщика. macOS-версия — проверена в бою.
- Приложения всегда «видят», что их запросы не проходят при выключенном VPN — неустранимо;
  важно лишь, что их байты к Google не уходят (честная формулировка из FAQ README).
- Windows: block-правила не перевесить allow'ом — поэтому подход «block на всех адаптерах,
  кроме туннеля», а не «allow на туннеле».
- pf на macOS не переживает `pfctl -d` третьими лицами и правки `/etc/pf.conf` другими
  тулзами — статус всегда можно проверить `ags`.
- Автодетект VPN-адаптера на Windows эвристический → в конфиге есть ручной override.
