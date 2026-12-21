# توسعه

## ساختار مخزن

```
src/                  فایل‌هایی که روی روتر نصب می‌شوند (همان ساختار /)
targets/<target>/     target.conf و فایل‌های مخصوص هر دستگاه (root/)
installer/            install.sh و rollback.sh که داخل بسته قرار می‌گیرند
tools/build-release.sh   ساخت dist/netpilot-<version>-<target>.tar.gz
tools/ovf/            ساخت فایل OVA برای VMware
hub/                  سرور پشتیبانی از راه دور (روی سرور شما، نه روتر)؛ docs/remote-support.md
tests/                تست‌هایی که بدون روتر اجرا می‌شوند
engines/<arch>/       باینری‌های موتور (در Git نیستند)
VERSION               نسخه
```

## ساخت بسته

```bash
sh tools/build-release.sh            # همه targetها
sh tools/build-release.sh whw01      # فقط یکی
```

خروجی `dist/netpilot-<version>-<target>.tar.gz` به‌همراه `.sha256` است. محتوای بسته:

- `install.sh`، `rollback.sh`، `target.conf` و `VERSION`
- `manifest.txt`: فهرست فایل‌ها
- `SHA256SUMS`: هش همه فایل‌ها
- `payload/`: فایل‌های روتر

آرشیو reproducible است: ترتیب، مالک و زمان فایل‌ها ثابت است.

برای افزودن دستگاه جدید، `targets/<name>/target.conf` را با `TARGET_BOARDS`، `TARGET_DISTRIB` و `TARGET_ARCH` بساز و فایل‌های مخصوص آن را در `targets/<name>/root/` بگذار.

## موتور AmneziaWG

باینری `netpilot-awg` در Git نیست. نسخه‌ای که در 0.13.1 آپلود شده بود ناقص بود: ۷۸۶ کیلوبایت به‌جای حدود ۳٫۷ مگابایت، با هش نادرست. برای ساخت بسته‌ای که AWG دارد:

```bash
cp /path/to/netpilot-awg engines/armv7/netpilot-awg     # یا engines/amd64/
sh tools/build-release.sh whw01
```

یا `AWG_BINARY=/path/to/netpilot-awg`. باینری فقط وقتی وارد بسته می‌شود که SHA-256 آن با `src/usr/share/netpilot/awg-engine.json` برابر باشد:

| معماری | SHA-256 |
|---|---|
| armv7 | `c57d9f831e267b3f6e0eefb76d5856d88ea125ca467ead0c928f77d7669c7a45` |
| amd64 | `633ba12b04165ea24186c0220b04bed40c993e8781ea2ed430c4eeeed3547cfe` |

اگر هش برابر نباشد، ساخت متوقف می‌شود. اگر باینری نباشد، بسته بدون AWG ساخته می‌شود.

## تست‌ها

```bash
sudo sh tests/run-all.sh
```

| تست | آنچه بررسی می‌شود |
|---|---|
| syntax shell | همه اسکریپت‌ها با `busybox sh -n`، همان پوسته OpenWrt |
| shellcheck | خطاها و هشدارها |
| ucode | `ucode -c` روی همه ماژول‌ها |
| JavaScript و JSON | `node --check` و `jq` |
| `apply-mode.test.sh` | اجرای `apply-mode.sh` با شبیه‌ساز `uci`، `ip` و `ifstatus`، و بررسی قوانین تولیدشده با `nft -c` واقعی: پوشش شبکه مهمان، علامت‌گذاری DNS، بازگرداندن DNS و offloading، حالت مسدود، رد حالت نامعتبر |
| `setup-module.test.sh` | ماژول `netpilot_setup` با ماژول‌های جایگزین uci/ubus (`tests/ucode-stubs/`): اعتبارسنجی ورودی، پشتیبان‌گیری، و رد آرشیو آلوده (لینک، `..`، مسیر بیرونی) |
| `build.test.sh` | ساخت هر دو بسته، تطبیق manifest و هش، نبود کلید خصوصی، بسته سرور پشتیبانی و پیش‌تنظیم آن، و ساخت OVF از دیسک آزمایشی |
| `support-hub.test.sh` | پشتیبانی از راه دور سرتاسری: sshd واقعی با همان تنظیم `hub/install.sh`، سرور `hub/netpilot-hub.py`، ماژول `support-hub.uc` روتر و تونل dropbear، و یک پنل آزمایشی. ورود پشتیبان، PIN اشتباه و درست، بلیت یک‌بارمصرف، تزریق نشست ورود، محدودیت کلید به یک پورت، جلوگیری از جعل کد دستگاه، پایان جلسه و انقضا، ساخت کد از سخت‌افزار (MAC، UUID، یکسان ماندن پس از reset) و تأیید کلید تازه پس از reset. به root، `sshd` و `dbclient` نیاز دارد |

`nft -c` به CAP_NET_ADMIN نیاز دارد، پس با root اجرا کن.

ابزارهای لازم: `busybox`، `shellcheck`، `nftables`، `jq`، `nodejs`، `python3`، `qemu-utils`، `libxml2-utils` و ucode. ucode را از سورس بساز. روش آن در `.github/workflows/ci.yml` هست. ماژول‌های uci و ubus لازم نیستند.

## CI

`.github/workflows/ci.yml` در هر Push و Pull Request:

1. ucode را می‌سازد.
2. `tests/run-all.sh` را اجرا می‌کند.
3. بسته‌ها را می‌سازد و به‌عنوان artifact نگه می‌دارد.

## قواعد کد

- **shell:** ash و busybox (بدون bashism). در اسکریپت‌هایی که `set -e` دارند، `$(uci -q get ...)` برای گزینه‌ای که شاید وجود نداشته باشد را با `|| true` یا `|| echo <پیش‌فرض>` بنویس، وگرنه اسکریپت متوقف می‌شود.
- **ucode:** برنامه‌ها با آرایه آرگومان و نقل‌قول اجرا شوند. ورودی RPC قبل از استفاده با الگوی محدود اعتبارسنجی شود.
- **رابط کاربری:** فقط از `node()` و `el()` استفاده کن. `E()` را مستقیم صدا نزن (به [security.md](security.md) نگاه کن). متن‌ها فارسی باشند.
- هر تغییری که روی مسیر ترافیک اثر دارد باید در `tests/apply-mode.test.sh` پوشش داده شود.
