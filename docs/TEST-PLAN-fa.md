# برنامه تست واقعی روی VMware و روترهای پشتیبانی‌شده

## مرحله ۱: استقرار
- گرفتن Snapshot و ثبت SHA256 ZIP.
- انتقال SCP؛ اجرای `sh install-vmware.sh` یا `sh install-router.sh`.
- بررسی `ubus list netpilot netpilot_plus netpilot_next` و `logread | tail -80`.
- بررسی عدم تغییر `/etc/config/network`, `/etc/config/dhcp`, `/etc/config/firewall` صرفاً در مرحله نصب.
- بازکردن پنل در Chrome/Firefox دسکتاپ و موبایل و بررسی تب‌های VPN، امنیت و Wi-Fi.
- تست ورود و خروج با نشست LuCI و در صورت نصب تم اختصاصی، بازگشت با SSH.

## مرحله ۲: WAN / WLAN / DHCP
- آزمایش DHCP/PPPoE/Static در شبکه تستی نه شبکه اصلی مشتری.
- رزرو IP، تشخیص تداخل، تمدید Lease، بررسی دستگاه آفلاین.
- روی روتر فیزیکی تست کانال 2.4 و 5، WPA2/WPA3 و بازیابی از قطع Wi-Fi.

## مرحله ۳: VPN و Split Routing (هنوز اجرا نشده)
- WireGuard با کانفیگ مجاز، Handshake واقعی و IP خارجی تونل.
- تست ایران مستقیم، خارج از WG، و استثناهای IP دستی با tcpdump روی eth/WG.
- کشتن فرآیند/قطع UDP VPN و بررسی عدم خروج خارجی به WAN.
- IPv6 و DNS با چند Resolver مستقل، Happy Eyeballs، NAT و قطع WAN.
- سناریوی خراب‌شدن rule-set ایران، reboot و rollback فایروال.
- OpenVPN، AWG، OpenConnect و Subscription فقط پس از یکپارچه‌سازی موتورهای مربوط.

## مرحله ۴: Remote / Security
- Tailscale با ACL اختصاصی مشتری، لغو دسترسی، تست وقتی VPN کاربر قطع است.
- اسکن پورت WAN و LAN، بررسی SSH/uhttpd فقط LAN/Tailscale.
- آزمون CSRF، ACLهای rpcd، validation، خطاهای HTTP، XSS و command injection.
- بررسی اتصال پس از آپدیت OpenWrt، فضای ذخیره‌سازی و RAM روی هر دستگاه.

## شرایط قبولی نسخه نهایی
نسخه نهایی وقتی اعلام می‌شود که تمام تست‌های فوق در VMware **و** مدل/ریویژن‌های مشخص روترها نتیجه Pass داشته باشند، و با قطع VPN هیچ نشت ناخواسته DNS/IPv4/IPv6 ایجاد نشود. صرف `node --check` یا `ash -n` برای تأیید تولیدی کافی نیست.
