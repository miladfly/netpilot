# معماری NetPilot

## لایه‌ها

```
مرورگر ── LuCI (نشست و ACL) ── console.js
                                   │ ubus JSON-RPC
                              rpcd + ucode
        netpilot · netpilot_plus · netpilot_next · netpilot_control · netpilot_setup
                                   │
               /usr/libexec/netpilot/*.sh  (apply-mode، vpn-control، ...)
                                   │
          UCI (netpilot، network، firewall، dhcp) · nftables · ip rule/route · procd
```

- **رابط کاربری:** فایل `www/luci-static/resources/view/netpilot/console.js` یک view در LuCI است. هیچ مسیر HTTP جداگانه‌ای وجود ندارد؛ هر فراخوانی از ACL `luci-app-netpilot` عبور می‌کند.
- **ماژول‌های rpcd** (`usr/share/rpcd/ucode/`):

| شیء ubus | مسئولیت |
|---|---|
| `netpilot` | وضعیت پایه، WAN، Wi-Fi، حالت، سرور WireGuard، تأیید تغییر IP |
| `netpilot_plus` | مانیتور ترافیک، DHCP، رزرو IP، مسیرها، reboot |
| `netpilot_next` | واردکردن OpenVPN، IP عمومی، عیب‌یابی |
| `netpilot_control` | پروفایل‌ها، اشتراک، Failover، Bypass، پشتیبانی، محدودیت دستگاه، گزارش‌ها |
| `netpilot_setup` | ویزارد، محافظت DNS، پشتیبان و بازگردانی، بررسی سلامت |

- **ACL:** `usr/share/rpcd/acl.d/luci-app-netpilot.json`. متدهای خواندنی در `read` هستند و هر چیزی که تغییری ایجاد می‌کند یا اطلاعات حساس برمی‌گرداند (مثل گزارش سیستم و پشتیبان) در `write`.

## مسیریابی

`apply-mode.sh <mode>` تنها نقطه‌ای است که مسیر ترافیک را تغییر می‌دهد. حالت‌ها: `off`، `blocked`، `wireguard`، `proxy`، `openvpn`، `openconnect`، `awg`، `l2tp` و `pptp`. اجرای همزمان با قفل `/var/lock/netpilot-route.lock` جلوگیری می‌شود.

### علامت‌ها و جدول‌ها

| علامت (fwmark) | جدول | اولویت قانون | کاربرد |
|---|---|---|---|
| `0x6e` | `22067` | 10050 | ترافیک VPN. پیش‌فرض: تونل، و اگر تونل نباشد `unreachable` |
| `0x6d` | `main` | 10040 | استثناهای مستقیم (دستگاه یا مقصد انتخابی) |
| `0x6f` | `22068` | 10045 | پرس‌وجوهای DNS خود روتر؛ فقط مسیر تونل |
| — | `23000–23099` | — | جدول اختصاصی هر پروفایل (آزمون مستقل) |
| — | `22100–22190` | — | جدول‌های آزمون Failover |

جدول `22067` همیشه یک مسیر `unreachable` با metric 500 دارد. اگر تونل قطع شود، بسته‌ها رد می‌شوند و به WAN نمی‌روند (fail-closed).

جدول `22068` عمداً `unreachable` ندارد: وقتی تونل نیست، جستجو به جدول بعدی (`main`) می‌رسد. این باعث می‌شود نام سرور VPN همچنان resolve شود و اتصال دوباره ممکن باشد. ترافیک کاربران در این حالت همچنان مسدود است.

### جدول‌های nftables

`inet netpilot_guard` در یک تراکنش اتمی جایگزین می‌شود و پیش از اعمال، با `nft -c` بررسی می‌شود:

- **`chain forward_guard`** (hook forward، priority -140): ترافیک شبکه‌های محافظت‌شده که به سمت مقصد غیرایرانی و غیرخصوصی است، اگر از رابط تونل خارج نشود `drop` می‌شود. IPv6 این شبکه‌ها در حالت VPN مسدود است تا از تونل IPv4 عبور نکند.
- **`chain mark_vpn`** (hook prerouting): علامت‌گذاری `0x6e` یا `0x6d` بر اساس مجموعه‌های `iran4`، `manual_vpn`، `manual_direct` و قانون هر دستگاه.
- **شبکه‌های محافظت‌شده:** هر zone فایروال که forwarding به `wan` دارد (`lan`، Wi-Fi مهمان، VLANها). شبکه‌ای که در `netpilot.main.guard_exclude` باشد کنار گذاشته می‌شود. فهرست در `/var/run/netpilot-guard-networks` ثبت می‌شود و hotplug هنگام بالا آمدن چنین شبکه‌ای گارد را دوباره می‌سازد.
- **`br-npout`:** پورت اختصاصی (مثلاً برای فایروال پایین‌دستی) همیشه فقط از VPN عبور می‌کند.

`ip netpilot_dns` (hook route output، فقط در حالت VPN با محافظت DNS): بسته‌های UDP/TCP پورت 53 که کاربر `dnsmasq` به مقصد عمومی می‌فرستد با `0x6f` علامت می‌خورند. `dns-guard.sh` همزمان سرورهای بالادستی dnsmasq را به `netpilot.dns.server` تغییر می‌دهد (DNS سرویس‌دهنده معمولاً به درخواستی که از IP تونل بیاید پاسخ نمی‌دهد). سرورهای مخصوص یک دامنه (`/corp.lan/10.0.0.53`) حفظ می‌شوند. تنظیمات قبلی در `netpilot.dns.saved_*` نگه داشته می‌شود و در `off` یا `blocked` برمی‌گردد.

### فایروال (fw4)

در حالت VPN zone `np_tunnel` با masquerade ساخته می‌شود و هر zone محافظت‌شده forwarding `np_forward_<zone>` به آن می‌گیرد. Flow offloading خاموش می‌شود، چون بسته‌های offload شده از علامت‌گذاری عبور نمی‌کنند. مقدار قبلی در `netpilot.main.saved_flow_offloading` ذخیره می‌شود و در `off` برمی‌گردد.

## سرویس‌ها (procd)

| سرویس | START | کار |
|---|---|---|
| `netpilot-boot-guard` | 18 | پیش از بالا آمدن شبکه، اگر حالت ذخیره‌شده VPN باشد `blocked` را اعمال می‌کند |
| `netpilot-support-guard` | 18 | در هر boot دسترسی پشتیبانی Tailscale و حساب ورود موقت پشتیبانی را پاک می‌کند |
| `netpilot-support-tunnel` | — | فعال نمی‌شود؛ فقط در طول یک جلسه پشتیبانی تونل dropbear به سرور پشتیبانی را نگه می‌دارد ([remote-support.md](remote-support.md)) |
| `netpilot-xray` / `netpilot-proxy` / `netpilot-openvpn` / `netpilot-awg` | 93–94 | موتورهای VPN (فقط وقتی پروفایل آن نوع فعال باشد) |
| `netpilot-lan-guard` | 94 | تایمر ۳۰۰ ثانیه‌ای بازگشت تغییر IP شبکه داخلی |
| `netpilot` | 95 | حالت ذخیره‌شده را پس از boot اعمال می‌کند. در توقف، حالت `blocked` اعمال می‌شود |
| `netpilot-controller` | 96 | هر ۱۰ ثانیه: نگهداری Bypass، وضعیت Tailscale، انقضای پشتیبانی (Tailscale و جلسه کد دستگاه)، حسابداری ترافیک، تعمیر مسیر تونل و آزمون سلامت |
| `netpilot-failover` | 96 | پایش و جابه‌جایی پروفایل‌ها |
| `netpilot-autobest` | 96 | انتخاب خودکار بهترین سرور Xray: در فاصله تعیین‌شده همه سرورها را با یک موتور جدا می‌سنجد و فقط وقتی سرور به‌وضوح بهتری باشد اتصال را عوض می‌کند (بیکار وقتی خاموش است) |
| `netpilot-whw01-led` | — | فقط WHW01: رنگ چراغ وضعیت |

`etc/hotplug.d/iface/96-netpilot`: با `ifup` در WAN یا در یک شبکه محافظت‌شده جدید، حالت دوباره اعمال می‌شود.

## فایل‌ها و داده‌ها

| مسیر | محتوا | دسترسی |
|---|---|---|
| `/etc/config/netpilot` | تنظیمات UCI | 600 |
| `/etc/netpilot/` | پروفایل‌ها، کلیدها، اشتراک‌ها، فهرست IP | 700 |
| `/etc/netpilot/iran4.txt` | رنج‌های IPv4 ایران (بسته همراه یا به‌روزشده) | |
| `/etc/netpilot/setup-done` | ویزارد کنسول دیگر خودکار باز نشود | |
| `/etc/netpilot-backup/` | پشتیبان‌های نصب و بازگردانی | 700 |
| `/usr/share/netpilot/VERSION`، `TARGET` | نسخه و نوع بسته | |
| `/var/run/netpilot-*` | وضعیت لحظه‌ای (دستگاه فعال، سلامت، شبکه‌های محافظت‌شده) | |
| `/var/run/netpilot-subtest/` | نتیجه آخرین سنجش سرورها (هر سرور: سالم، تأخیر، تعداد آزمون ناموفق) | |
| `/var/run/netpilot-autobest/history.json` | ۲۰ دور آخر انتخاب خودکار؛ با reboot پاک می‌شود | |

## راه‌اندازی اولیه

- **پنل:** `netpilot_setup.apply` همه ورودی‌ها را پیش از هر تغییری اعتبارسنجی می‌کند. تغییر IP شبکه داخلی آخرین مرحله است و با `set-lan-ip.sh start` انجام می‌شود: نسخه پشتیبان، تایمر بازگشت، و تأیید از آدرس جدید.
- **کنسول:** `netpilot-setup` از `set-lan-ip.sh apply` استفاده می‌کند که تایمر بازگشت ندارد. `/etc/profile.d/netpilot-setup.sh` آن را در اولین ورود محلی (نه SSH) باز می‌کند.
- **ایمیج OVF:** `/etc/uci-defaults/90-netpilot-appliance` در اولین boot نام دستگاه و منطقه زمانی را تنظیم می‌کند و `postinst.sh --image` را اجرا می‌کند.
