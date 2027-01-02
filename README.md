# NetPilot

پنل مدیریت شبکه و VPN برای OpenWrt 25.12، با رابط فارسی و راست‌به‌چپ.
NetPilot روی LuCI نصب می‌شود: ورود، نشست و دسترسی‌ها همان LuCI است و فقط نمای مدیریت جایگزین می‌شود.

**نسخه فعلی: 0.15.0** — [تغییرات](CHANGELOG.md)

## چه کاری انجام می‌دهد

- **VPN چندپروتکلی:** WireGuard، AmneziaWG، OpenVPN، VLESS / VMess / Trojan / Shadowsocks (با sing-box یا Xray)، OpenConnect، L2TP و PPTP. پروفایل‌ها ذخیره می‌شوند و از داشبورد با یک کلیک وصل می‌شوند.
- **اشتراک (Subscription):** دریافت فهرست سرورها از لینک اشتراک، آزمون سرعت و انتخاب.
- **مسیریابی هوشمند:** مقصدهای ایرانی مستقیم و بقیه از تونل. قانون دستی برای هر IP یا برای هر دستگاه.
- **Fail-closed:** اگر تونل قطع شود، ترافیک خارجی دستگاه‌های شبکه مسدود می‌شود و از اینترنت مستقیم خارج نمی‌شود. این شامل Wi-Fi مهمان و VLANها هم هست.
- **محافظت از نشت DNS:** در حالت VPN، پرس‌وجوهای DNS خود روتر هم از داخل تونل به DNS عمومی ارسال می‌شوند.
- **Failover:** اگر پروفایل اصلی از کار بیفتد، پروفایل پشتیبان جایگزین می‌شود و بعد از بازگشت اصلی، اتصال دوباره به آن برمی‌گردد.
- **Bypass:** سرویس‌ها، دامنه‌ها یا کشورهای انتخابی، مستقیم و بدون VPN.
- **سرور WireGuard:** دسترسی از راه دور. به‌طور پیش‌فرض فقط اینترنت باز است؛ دسترسی به شبکه داخلی را باید خودت روشن کنی.
- **دستگاه‌ها:** فهرست دستگاه‌ها، رزرو IP، محدودیت سرعت و سهمیه حجم.
- **راه‌اندازی و پشتیبان:** ویزارد راه‌اندازی اولیه، پشتیبان و بازگردانی تنظیمات، و بررسی سلامت با یک کلیک.
- **پشتیبانی از راه دور با کد دستگاه:** هر روتر یک کد ثابت دارد؛ مشتری «شروع جلسه» را می‌زند و پشتیبان با کد و PIN یک‌بارمصرف وارد پنل می‌شود. بدون پورت باز، با سرور پشتیبانی خودتان ([راهنما](docs/remote-support.md)).

## دستگاه‌های پشتیبانی‌شده

| هدف | سخت‌افزار | فایل نصب |
|---|---|---|
| `whw01` | Linksys Velop WHW01 با OpenWrt 25.12 (ipq40xx) | `netpilot-0.15.0-whw01.tar.gz` |
| `x86-64` | ماشین مجازی VMware / VirtualBox / Proxmox، یا PC با OpenWrt x86-64 | فایل `netpilot-0.15.0-vmware.ova` (آماده) یا `netpilot-0.15.0-x86-64.tar.gz` |

## نصب

- **VMware (فایل OVA):** [راهنمای VMware](docs/install-vmware.md). ماشین را Import کن، کنسول را باز کن و ویزارد کنسول IP ثابت، اینترنت و رمز را تنظیم می‌کند.
- **Linksys WHW01:** [راهنمای WHW01](docs/install-whw01.md).
- **Linksys MX2000 (Atlas 6):** [راهنمای MX2000](docs/install-mx2000.md).
- **روی OpenWrt موجود (x86-64):** همان روند WHW01 با فایل `x86-64`.

خلاصه نصب روی روتری که OpenWrt دارد:

```sh
cd /tmp && tar -xzf netpilot-0.15.0-<target>.tar.gz && cd netpilot-0.15.0-<target>
sh install.sh --check     # فقط بررسی؛ چیزی تغییر نمی‌کند
sh install.sh             # نصب یا ارتقا
```

نصب آدرس‌های LAN/WAN، DNS یا مسیر VPN را تغییر نمی‌دهد. پیش از نصب از همه‌چیز پشتیبان گرفته می‌شود و اگر نصب نیمه‌کاره شکست بخورد، خودکار برگردانده می‌شود. برای حذف یا بازگشت به نسخه قبل:

```sh
sh /etc/netpilot-backup/latest/rollback.sh
```

## مستندات

| سند | محتوا |
|---|---|
| [docs/install-vmware.md](docs/install-vmware.md) | ساخت و Import فایل OVA، نقش کارت‌های شبکه، ویزارد کنسول |
| [docs/install-whw01.md](docs/install-whw01.md) | نصب، ارتقا و بازگشت روی WHW01 |
| [docs/install-mx2000.md](docs/install-mx2000.md) | نصب OpenWrt و NetPilot روی Linksys MX2000 |
| [docs/user-guide.md](docs/user-guide.md) | کار با پنل: پروفایل‌ها، مسیریابی، Failover، Bypass، پشتیبان |
| [docs/architecture.md](docs/architecture.md) | نحوه کار مسیریابی، گارد، DNS، سرویس‌ها و فایل‌ها |
| [docs/security.md](docs/security.md) | مدل امنیتی، تضمین‌ها و محدودیت‌ها |
| [docs/troubleshooting.md](docs/troubleshooting.md) | مشکلات رایج و راه حل |
| [docs/development.md](docs/development.md) | ساختار مخزن، ساخت بسته، تست‌ها و CI |
| [docs/test-plan.md](docs/test-plan.md) | آزمون‌های لازم روی سخت‌افزار واقعی پیش از تحویل |

## وضعیت و محدودیت‌ها

- تست‌های خودکار در هر Push اجرا می‌شوند: قوانین nftables با `nft -c`، ماژول‌های ucode، اسکریپت‌ها با busybox ash و shellcheck، و ساخت بسته و OVF. ([development.md](docs/development.md))
- اتصال واقعی هر پروتکل VPN، Failover و رفتار Wi-Fi باید روی سخت‌افزار مقصد با [برنامه تست](docs/test-plan.md) تأیید شود. این بخش‌ها به محیط واقعی نیاز دارند و در CI قابل آزمون نیستند.
- باینری AmneziaWG در Git نگه داشته نمی‌شود. برای ساخت بسته‌ای که AWG دارد، باید باینری تأییدشده را جداگانه قرار دهی ([development.md](docs/development.md#موتور-amneziawg)).
- فونت IRANSans با اجازه صاحب پروژه همراه بسته است و مجوز متن‌باز ندارد. پیش از انتشار عمومی، مجوز بازنشر آن را بررسی کن. Vazirmatn تحت مجوز OFL است.

## مجوز و منابع

کد NetPilot متعلق به صاحب پروژه است. اجزای شخص ثالث مجوزهای خودشان را دارند: OpenWrt و LuCI، sing-box، Xray، amneziawg-go (مجوزها در `targets/whw01/root/usr/share/licenses/netpilot-awg/`) و فونت Vazirmatn (`OFL.txt`).
