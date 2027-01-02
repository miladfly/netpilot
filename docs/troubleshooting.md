# رفع مشکلات

اول **بررسی سلامت** را در پنل اجرا کن. بیشتر موارد زیر را آنجا هم می‌بینی.

## پنل باز نمی‌شود یا منوی NetPilot نیست

```sh
ubus list | grep netpilot          # باید پنج شیء نمایش داده شود
/etc/init.d/rpcd restart
rm -f /tmp/luci-indexcache /tmp/luci-modulecache/*
```

از LuCI خارج و دوباره وارد شو. در مرورگر `Ctrl+Shift+R` بزن.

## بعد از تغییر IP شبکه داخلی به پنل دسترسی ندارم

- ۵ دقیقه صبر کن: اگر تغییر تأیید نشود، آدرس قبلی خودکار برمی‌گردد.
- کامپیوترت را روی دریافت خودکار IP بگذار و کابل یا Wi-Fi را یک بار قطع و وصل کن.
- در VMware از کنسول ماشین `netpilot-setup --status` را اجرا کن تا آدرس فعلی را ببینی.

## VPN وصل است ولی اینترنت کار نمی‌کند

```sh
uci get netpilot.main.proxy_mode
cat /var/run/netpilot-active-device
ip -4 route show table 22067       # باید default dev <تونل> داشته باشد
ip -4 rule | grep -E '0x6e|0x6f'
nft list table inet netpilot_guard | head -40
```

- اگر جدول 22067 فقط `unreachable` دارد، تونل بالا نیامده است. پروفایل را دوباره وصل کن و `logread | grep -i netpilot` را بررسی کن.
- اگر سایت‌ها باز نمی‌شوند ولی IP کار می‌کند، مشکل DNS است. `nslookup openwrt.org 127.0.0.1` را اجرا کن. اگر جواب نداد، سرورهای DNS در محافظت DNS را عوض کن.

## می‌خواهم موقتاً NetPilot همه ترافیک را آزاد کند

در پنل حالت **«VPN خاموش»** را انتخاب کن. یا از SSH:

```sh
uci set netpilot.main.proxy_mode=off && uci commit netpilot
/usr/libexec/netpilot/apply-mode.sh off
```

## Wi-Fi مهمان اینترنت ندارد

در حالت VPN، همه شبکه‌هایی که به اینترنت راه دارند از گارد عبور می‌کنند. اگر شبکه مهمان باید بدون VPN مستقیم باشد:

```sh
uci add_list netpilot.main.guard_exclude=guest && uci commit netpilot
/usr/libexec/netpilot/apply-mode.sh "$(uci get netpilot.main.proxy_mode)"
```

## سرعت اینترنت پس از روشن کردن VPN کم شده

برای کار کردن مسیریابی، Flow offloading خاموش می‌شود. روی سخت‌افزار ضعیف این روی سرعت اثر دارد. با حالت «VPN خاموش» مقدار قبلی برمی‌گردد.

## Bypass دامنه کار نمی‌کند

- «آماده‌سازی DNS» در صفحه Bypass را بزن تا dnsmasq-full نصب شود. گزارش در `/etc/netpilot/dns-engine-backup/install.log` است.
- دستگاهی که DNS خصوصی یا DoH دارد (مثلاً مرورگری با Secure DNS)، از DNS روتر استفاده نمی‌کند. در این حالت Bypass دامنه روی آن کار نمی‌کند.

## نصب شکست خورد

نصب‌کننده خودکار همه چیز را برمی‌گرداند. پیام خطای آخر را ببین:

| پیام | معنی |
|---|---|
| `checksum mismatch` | فایل ناقص دانلود شده؛ دوباره دریافت کن |
| `missing packages` | `sh install.sh --install-deps` |
| `not enough space` | فضای `/overlay` کم است؛ بسته‌های اضافی را حذف کن |
| `board ... is not supported` | بسته را برای دستگاه درست دانلود کن (`whw01` یا `x86-64`) |

## بازگشت کامل

```sh
sh /etc/netpilot-backup/latest/rollback.sh
```

پشتیبان‌های قبلی در `/etc/netpilot-backup/` هستند. هر کدام `rollback.sh` خودش را دارد.
