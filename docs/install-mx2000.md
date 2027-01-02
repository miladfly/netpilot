# نصب روی Linksys MX2000 (Atlas 6)

MX2000 در OpenWrt 25.12 پشتیبانی رسمی دارد (هدف `qualcommax/ipq50xx`، پردازنده IPQ5018، نام برد `linksys,mx2000`). NetPilot فریم‌ور نیست: اول OpenWrt را نصب می‌کنی، بعد بسته `netpilot-<نسخه>-mx2000.tar.gz` را روی آن.

> این بسته روی MX2000 واقعی آزمایش نشده است. بررسی‌های نصب‌کننده (نوع دستگاه، هش فایل‌ها، فضا) و بازگشت خودکار در صورت خطا فعال‌اند، ولی پیش از استفاده روزمره [برنامه تست](test-plan.md) را اجرا کن.

## ۱. نصب OpenWrt

1. از [Firmware Selector](https://firmware-selector.openwrt.org/) مدل **Linksys MX2000** و آخرین نسخه **25.12.x** را انتخاب کن و دو فایل را بگیر:
   - `...-linksys_mx2000-squashfs-factory.bin` برای نصب از فریم‌ور Linksys
   - `...-linksys_mx2000-squashfs-sysupgrade.bin` برای ارتقاهای بعدی از خود OpenWrt
2. کامپیوتر را با کابل به یکی از پورت‌های LAN وصل کن.
3. وارد صفحه مدیریت Linksys شو و در بخش به‌روزرسانی دستی فریم‌ور (Manual firmware update) فایل `factory.bin` را بده. صبر کن تا روتر چند دقیقه بعد خودش راه‌اندازی مجدد شود.
4. حالا روتر روی `192.168.1.1` است و Wi-Fi خاموش است. با `ssh root@192.168.1.1` یا LuCI وارد شو و فوراً رمز root بگذار (`passwd`).

**دو پارتیشن:** Linksys دو نسخه فریم‌ور نگه می‌دارد و OpenWrt روی پارتیشن دیگر نصب می‌شود. اگر روتر چند بار پشت سر هم نتواند بالا بیاید، به فریم‌ور قبلی برمی‌گردد. برای جزئیات و روش بازگشت به فریم‌ور Linksys، صفحه MX2000 در ویکی و انجمن OpenWrt را ببین.

## ۲. اینترنت روتر

کابل اینترنت را به پورت **WAN** بزن (پورت‌های دیگر `lan1` تا `lan3` هستند). NetPilot بسته‌های لازم را از اینترنت نصب می‌کند، پس روتر باید اینترنت داشته باشد:

```sh
ping -c 2 downloads.openwrt.org
```

## ۳. نصب NetPilot

بسته `netpilot-<نسخه>-mx2000.tar.gz` را از بخش Artifacts آخرین اجرای CI یا از Release بگیر. از کامپیوتر:

```bash
scp -O netpilot-0.15.0-mx2000.tar.gz root@192.168.1.1:/tmp/
```

روی روتر:

```sh
cd /tmp && tar -xzf netpilot-0.15.0-mx2000.tar.gz && cd netpilot-0.15.0-mx2000
sh install.sh --check
sh install.sh --install-deps
```

- `--check` چیزی را تغییر نمی‌دهد: نوع دستگاه (`linksys,mx2000` روی `qualcommax/ipq50xx`)، نسخه OpenWrt، هش همه فایل‌ها، بسته‌های لازم و فضای آزاد را بررسی می‌کند.
- `--install-deps` بسته‌های پایه‌ای را که نیست (`luci`، `rpcd-mod-ucode`، `curl`، `ca-bundle`، `ip-full`، `flock`، `jsonfilter`) با `apk` نصب می‌کند.
- نصب آدرس LAN و WAN، DNS و مسیر VPN را تغییر نمی‌دهد، از تنظیمات فعلی پشتیبان می‌گیرد و اگر مرحله‌ای شکست بخورد همه چیز را برمی‌گرداند.

بعد از نصب یک بار از LuCI خارج و دوباره وارد شو تا منوی NetPilot ظاهر شود.

## ۴. موتورهای VPN

فضای فلش MX2000 (NAND ۲۵۶ مگابایت) برای همه موتورها کافی است. پیش از نصب، فضا را ببین:

```sh
df -h /overlay
```

برای اشتراک‌ها، لینک‌های VLESS/VMess/Trojan/Shadowsocks و «انتخاب خودکار بهترین سرور»:

```sh
apk update && apk add xray-core sing-box kmod-tun
```

بقیه موتورها را می‌توانی از خود پنل (دکمه «نصب موتور» کنار هر نوع اتصال) یا با SSH نصب کنی:

```sh
apk add wireguard-tools kmod-wireguard luci-proto-wireguard
apk add openvpn-openssl
```

**AmneziaWG** فقط در بسته‌ای هست که با باینری تأییدشده ARM64 ساخته شده باشد ([development.md](development.md#موتور-amneziawg)). بسته پیش‌فرض MX2000 آن را ندارد.

## ۵. Wi-Fi

OpenWrt بعد از نصب Wi-Fi را خاموش نگه می‌دارد. در صفحه **شبکه Wi-Fi** پنل، رادیوهای 2.4 و 5 گیگاهرتز را روشن کن، نام و رمز بگذار و ذخیره کن.

## ارتقای بعدی

برای نسخه جدید NetPilot همان دستورهای بخش ۳ را اجرا کن؛ پروفایل‌ها و تنظیمات نگه داشته می‌شوند.

برای ارتقای خود OpenWrt (`sysupgrade.bin`)، اول از صفحه «راه‌اندازی و پشتیبان» فایل پشتیبان بگیر. بسته‌هایی که با `apk` نصب کرده‌ای بعد از ارتقا باید دوباره نصب شوند، و بعد NetPilot را دوباره نصب کن.

## بازگشت

```sh
sh /etc/netpilot-backup/latest/rollback.sh
```

NetPilot حذف می‌شود (یا در ارتقا، نسخه قبلی برمی‌گردد) و تنظیمات `network`، `firewall`، `dhcp` و `wireless` به وضعیت زمان نصب برمی‌گردد. خود OpenWrt دست نمی‌خورد.
