# نصب روی VMware (فایل OVA)

نسخه VMware یک ماشین مجازی آماده است: OpenWrt x86-64 همراه NetPilot و بسته‌های لازم (LuCI، WireGuard، dnsmasq-full برای Bypass و open-vm-tools).

## ۱. ساخت فایل OVA

روی یک سیستم لینوکس (یا WSL)، در ریشه مخزن:

```bash
sudo apt install build-essential gawk unzip zstd rsync python3 qemu-utils jq libxml2-utils curl
```

```bash
sh tools/build-release.sh x86-64
```

```bash
sh tools/ovf/build-ovf.sh
```

اسکریپت Image Builder رسمی OpenWrt را از `downloads.openwrt.org` دریافت می‌کند، checksum آن را بررسی می‌کند و ایمیج را می‌سازد. خروجی:

| فایل | کاربرد |
|---|---|
| `dist/netpilot-0.15.0-vmware.ova` | یک فایل برای Import |
| `dist/netpilot-0.15.0-vmware/` | همان محتوا به‌صورت OVF + VMDK + `.mf` |

تنظیمات اختیاری با متغیر محیطی:

| متغیر | پیش‌فرض | توضیح |
|---|---|---|
| `OPENWRT_VERSION` | `25.12.7` | نسخه OpenWrt؛ آخرین نسخه پایدار 25.12 را بگذار |
| `VM_MEMORY_MB` | `512` | حافظه ماشین |
| `VM_CPUS` | `1` | تعداد پردازنده |
| `VM_DISK_MB` | `256` | اندازه پارتیشن ریشه |

اگر ایمیج x86-64 را جای دیگری ساخته‌ای: `sh tools/ovf/build-ovf.sh --image openwrt-...-squashfs-combined.img.gz`

## ۲. Import در VMware

- **Workstation / Player:** File → Open → فایل `.ova`.
- **ESXi / vSphere:** Create / Register VM → Deploy a virtual machine from an OVF or OVA file.

ماشین دو کارت شبکه دارد. ترتیب آن‌ها مهم است:

| کارت VMware | داخل OpenWrt | نقش | به چه وصل شود |
|---|---|---|---|
| Network adapter 1 | `eth0` | **LAN** | شبکه‌ای که کلاینت‌ها در آن هستند (مثلاً یک LAN Segment یا Host-only) |
| Network adapter 2 | `eth1` | **WAN** | اینترنت: NAT یا Bridged |

اگر جای کارت‌ها اشتباه است، لازم نیست VMware را تغییر دهی. در ویزارد کنسول، گزینه «نقش کارت‌های شبکه» را انتخاب کن.

## ۳. ویزارد کنسول: IP ثابت و اینترنت

ماشین را روشن کن و کنسول VMware را باز کن. وقتی پیام `Please press Enter to activate this console` ظاهر شد، Enter بزن. در اولین ورود، **ویزارد NetPilot خودکار باز می‌شود**:

صفحه کنسول VMware فونت فارسی ندارد و متن راست‌به‌چپ را نمی‌چیند، پس ویزارد آنجا **انگلیسی** نمایش داده می‌شود. از طریق SSH یا کنسول سریال فارسی است. با گزینه `L` یا `netpilot-setup --lang fa` (یا `en`) می‌توانی زبان را عوض کنی.

```
  1) Quick setup (all steps)
  2) Static LAN address
  3) Internet connection (DHCP / static IP / PPPoE)
  4) Network card roles (LAN / WAN)
  5) Admin password
  6) Time zone
  L) Farsi / Persian (readable over SSH)
  0) Exit
```

گزینه ۱ همه مراحل را به ترتیب انجام می‌دهد:

1. **کارت‌های شبکه:** هر کارت با MAC و وضعیت کابلش نمایش داده می‌شود. پورت LAN و WAN را تأیید کن.
2. **IP ثابت شبکه داخلی:** مثلاً `192.168.50.1` با ماسک `255.255.255.0`. فقط آدرس خصوصی پذیرفته می‌شود. اگر با شبکه WAN هم‌پوشانی داشته باشد هم رد می‌شود.
3. **اینترنت:** DHCP (برای NAT یا Bridged در VMware)، IP ثابت (IP، ماسک، Gateway و DNS) یا PPPoE. ویزارد تا ۱۰ ثانیه برای گرفتن آدرس صبر می‌کند و نتیجه را نشان می‌دهد.
4. **رمز مدیر:** برای پنل و SSH.

در کنسول تغییر IP بلافاصله اعمال می‌شود و تایمر بازگشت ندارد، چون ارتباط کنسول با تغییر IP قطع نمی‌شود. ویزارد را هر زمان می‌توان دوباره اجرا کرد:

```sh
netpilot-setup
netpilot-setup --status
netpilot-setup --lang fa
```

## ساخت OVA با تنظیمات آماده (بدون ویزارد)

اگر IPهای شبکه از قبل معلوم‌اند، می‌توان OVA را با همان تنظیمات ساخت تا بعد از import مستقیم با آن آدرس‌ها بالا بیاید:

```sh
cp tools/ovf/site.conf.example my-site.conf   # این فایل را در گیت نگذار
tools/ovf/build-ovf.sh --site my-site.conf
```

در فایل، IP و ماسک LAN، اتصال WAN (DHCP یا IP ثابت با Gateway)، DNS، مسیرهای برگشت به شبکه‌های پشت فایروال (`ROUTES`) و روشن یا خاموش بودن DHCP روی LAN تعیین می‌شود. همه مقادیر هنگام ساخت بررسی می‌شوند؛ مثلاً آدرس شبکه یا broadcast، Gateway بیرون از شبکه WAN، یا هم‌پوشانی LAN و WAN رد می‌شود. روی شبکه‌های /29 و کوچک‌تر، DHCP به‌طور پیش‌فرض خاموش است. در این فایل رمز یا کلید VPN نگذار.

خروجی `dist/netpilot-<نسخه>-vmware-<SITE_NAME>.ova` است.

## منوی کنسول برای مواقع اضطراری

با هر ورود به کنسول VMware (زدن Enter روی صفحه)، منوی NetPilot خودکار باز می‌شود تا اگر از پنل دسترسی نداری، بتوانی IP شبکه داخلی، اینترنت، نقش کارت‌ها، رمز و **مسیرهای برگشت** (گزینه ۷) را درست کنی. گزینه `0` به خط فرمان می‌رود. از طریق SSH منو خودکار باز نمی‌شود؛ آنجا `netpilot-setup` را بزن.

## ۴. ورود به پنل

از کامپیوتری که به شبکه LAN ماشین وصل است، به `http://<IP شبکه داخلی>/` برو (پیش‌فرض `http://192.168.1.1/`) و با کاربر `root` و رمزی که گذاشتی وارد شو. NetPilot در منوی LuCI است. اگر ویزارد پنل هنوز اجرا نشده باشد، خودکار باز می‌شود.

## نکته‌ها

- **Snapshot:** پیش از تغییرات بزرگ، از ماشین Snapshot بگیر.
- **کنترلر دیسک:** IDE است تا کرنل OpenWrt بدون درایور اضافه آن را ببیند. **کارت شبکه:** E1000. اگر کارت‌ها را بعداً به VMXNET3 تغییر دهی، درایورش (`kmod-vmxnet3`) در ایمیج هست.
- **ساعت:** با همگام‌سازی ساعت VMware Tools و NTP تنظیم می‌شود. ساعت اشتباه باعث خطای TLS در VPN می‌شود.
- **Wi-Fi:** ماشین مجازی رادیو ندارد و بخش Wi-Fi پنل خالی است.
