# Настройка VPN-маршрутизации для Antigravity / Google

Kill switch из этого репозитория — это **страховка** (фаервол ОС). Чтобы Google реально
ходил через VPN, в вашем VPN-клиенте нужно настроить **по-доменную маршрутизацию**:
гугловые домены — через туннель, локальные/российские — напрямую.

## 1. Что должно уметь приложение

Любой VPN-клиент с поддержкой:
- **TUN-режима** (системный туннель, не только прокси в браузере);
- **маршрутизации по доменам** (routing profiles / rules);
- **kill switch** в настройках;
- **Remote DNS / DoH через туннель**.

Примеры: Incy, Clash Verge / ClashX / Stash, sing-box, v2rayN / NekoBox, Surge.

## 2. Домены через VPN (правило Proxy)

Добавьте в профиль маршрутизации (тип направления — Proxy / через VPN):

```
# Antigravity
antigravity.google
antigravity.google.com
antigravity-unleash.goog
antigravity-hub-auto-updater-974169037036.us-central1.run.app
jetski-webchannel.googleapis.com

# Весь Google одним списком (почта, YouTube, Play, Gemini, AI Studio, OAuth, статика)
google.com
googleapis.com
accounts.google.com
myaccount.google.com
apis.google.com
goog
google.ai
withgoogle.com
gstatic.com
googleusercontent.com
gvt1.com
edgedl.me.gvt1.com

# YouTube и прочие гугловые (видео-CDN, реклама, аналитика, второй TLD)
youtube.com
googlevideo.com
ytimg.com
ggpht.com
youtubeusercontent.com
youtubekids.com
doubleclick.net
google-analytics.com
googletagmanager.com
googletagservices.com
googleadservices.com
recaptcha.net
googleapis.cn
gvt2.com
android.com
chromium.org
golang.org
firebaseio.com
firebaseapp.com
goo.gl
g.co
gmail.com

# Часто уже присутствует в профилях (API-эндпоинты IDE)
aicode.googleapis.com
daily-cloudcode-pa.googleapis.com
cloudcode-pa.googleapis.com
```

Правила доменов обычно работает «по суффиксу»: `googleapis.com` покрывает все
поддомены (oauth2, AI-эндпоинты, бэкенды), `goog` покрывает `*.goog`.

## 3. Домены напрямую (правило Direct)

Ваши локальные сервисы — мимо VPN, для скорости:

```
ru
su
яндекс
yandex
vk
avito
sberbank
mail.ru
ozon
wildberries
gosuslugi
```

## 4. DNS

- **Remote DNS = DoH** (например, `https://cloudflare-dns.com/dns-query` или 1.1.1.1) —
  DNS-запросы уходят через туннель и не видны провайдеру.
- Локальный/провайдерский DNS для гугловых доменов использовать нельзя — это утечка.

## 5. Kill switch клиента

В настройках VPN-приложения включите:
- **TUN-режим** — вкл;
- **Kill switch** — вкл (если туннель упал, трафик глотается внутри мёртвого туннеля);
- **Автоподключение** — по желанию;
- **Маршрутизация / Routing profiles** — вкл.

## 6. Применение и проверка

1. После **любой** правки конфига маршрутизации переподключите туннель (выкл → вкл).
2. VPN включён: в браузере откройте google.com → работает; проверьте, что видимый
   «My IP» на гугловых сервисах — зарубежный.
3. VPN выключен: `curl -m 5 https://www.google.com` — виснет/обрывается;
   `curl -m 5 https://ya.ru` — работает. `aglog` покажет `[SWALLOWED]` (глотает
   kill switch клиента) и `[PF-BLOCK]` (доработал фаервол-страховкой).
4. Бэкап: перед ручной правкой конфигов клиента сохраните оригинал файла —
   откат всегда делается возвратом бэкапа + переподключение туннеля.

## Почему фаервол-слой всё равно нужен

Список доменов в маршрутизации никогда не бывает исчерпывающим: приложения ходят и на
«неизвестные» гугловые хосты (раздача обновлений, телеметрия, новые API). Фаервол
блокирует по **IP-диапазонам** (вся принадлежность Google, ~1300 префиксов), так что
даже домен, которого нет в списке маршрутизации, напрямую до Google не дойдёт — либо
через туннель, либо никуда.
