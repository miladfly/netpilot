'use strict';
// NetPilot setup: first-run wizard, DNS protection, settings backup/restore and
// a one-click health check. Exposed as ubus object "netpilot_setup"; the ACL in
// /usr/share/rpcd/acl.d/luci-app-netpilot.json limits it to logged-in admins.
let fs = require('fs');
let uci = require('uci');
let bus = require('ubus').connect();

// LAN-style address of a network section as [ip, mask]. OpenWrt 25.12 stores
// `list ipaddr 'a.b.c.d/nn'` without netmask; older releases use ipaddr + netmask.
function npAddr(c, sec) {
	let v = c.get('network', sec, 'ipaddr'), m = c.get('network', sec, 'netmask');
	if (type(v) == 'array') v = v[0];
	v = (type(v) == 'string') ? v : '';
	let p = match(v, /^([0-9.]+)\/([0-9]+)$/);
	if (p) {
		v = p[1];
		let n = +p[2];
		if (!m && n >= 1 && n <= 32) {
			let o = [];
			for (let i = 0; i < 4; i++) { let b = n >= 8 ? 8 : (n > 0 ? n : 0); push(o, 256 - (1 << (8 - b))); n -= b; }
			m = join('.', o);
		}
	}
	return [v, m || '255.255.255.0'];
}

function q(a) { return "'" + replace('' + a, /'/g, "'\\''") + "'"; }
function run(args) {
	let p = fs.popen(join(' ', map(args, q)) + ' 2>&1', 'r');
	if (!p) return '';
	let out = p.read('all') || ''; p.close(); return trim(out);
}
function sh(cmd) { return run(['/bin/sh', '-c', cmd]); }
function reply(ok, message, extra) { let r = { ok: ok, message: message }; for (let k in extra || {}) r[k] = extra[k]; return r; }
function valid(s, re, max) { return type(s) == 'string' && length(s) <= max && match(s, re) != null; }
function ip(s) {
	if (!valid(s, /^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$/, 15)) return false;
	for (let n in split(s, '.')) if (+n > 255) return false;
	return true;
}
function ipnum(s) { let n = 0; for (let v in split(s, '.')) n = n * 256 + (+v); return n; }
function maskOk(m) {
	if (!ip(m)) return false;
	let n = ipnum(m), seenZero = false;
	for (let b = 31; b >= 0; b--) {
		let bit = (n >> b) & 1;
		if (bit == 1 && seenZero) return false;
		if (bit == 0) seenZero = true;
	}
	return n != 0;
}
function shortOutput(s) { return substr(s, 0, 400); }

// Timezones offered by the wizard; Iran has had no daylight saving since 2022.
const ZONES = {
	'Asia/Tehran': '<+0330>-3:30',
	'UTC': 'UTC0',
	'Asia/Dubai': '<+04>-4',
	'Europe/Istanbul': '<+03>-3',
	'Europe/Berlin': 'CET-1CEST,M3.5.0,M10.5.0/3',
	'Europe/London': 'GMT0BST,M3.5.0/1,M10.5.0',
	'America/New_York': 'EST5EDT,M3.2.0,M11.1.0'
};

function systemSection(c) { let n = null; c.foreach('system', 'system', s => { if (n == null) n = s['.name']; }); return n; }
function rootHasPassword() {
	for (let ln in split(fs.readfile('/etc/shadow') || '', '\n')) {
		let f = split(ln, ':');
		if (f[0] == 'root') return length(f[1] || '') > 1 && f[1] != '*' && substr(f[1], 0, 1) != '!';
	}
	return false;
}
function wanStatus() {
	let s = bus.call('network.interface.wan', 'status', {}) || {};
	let addr = (s['ipv4-address'] || [])[0] || {};
	let route = filter(s.route || [], r => r.target == '0.0.0.0')[0] || {};
	return { up: !!s.up, device: s.l3_device || s.device || '', ip: addr.address || '', mask: addr.mask || 0,
		gateway: route.nexthop || '', dns: s['dns-server'] || [], uptime: s.uptime || 0 };
}
function ethernetPorts() {
	let out = [];
	for (let p in fs.glob('/sys/class/net/*') || []) {
		let name = replace(p, /^.*\//, '');
		if (!match(name, /^(eth|lan|wan)[0-9]*$/) && name != 'wan' && name != 'lan') continue;
		let mac = trim(fs.readfile(p + '/address') || ''), carrier = trim(fs.readfile(p + '/carrier') || '0') == '1';
		push(out, { name: name, mac: mac, link: carrier });
	}
	return sort(out, (a, b) => a.name < b.name ? -1 : 1);
}

function state() {
	let c = uci.cursor(), sys = systemSection(c);
	let lanPending = trim(fs.readfile('/etc/netpilot/lan-migration/pending') || '');
	let dnsServers = c.get('netpilot', 'dns', 'server') || [];
	return reply(true, 'وضعیت راه‌اندازی', {
		version: trim(fs.readfile('/usr/share/netpilot/VERSION') || ''),
		target: trim(fs.readfile('/usr/share/netpilot/TARGET') || ''),
		setup_done: fs.access('/etc/netpilot/setup-done') == true,
		password_set: rootHasPassword(),
		hostname: sys ? (c.get('system', sys, 'hostname') || 'OpenWrt') : 'OpenWrt',
		timezone: sys ? (c.get('system', sys, 'zonename') || 'UTC') : 'UTC',
		timezones: sort(keys(ZONES)),
		lan: { ip: npAddr(c, 'lan')[0], mask: npAddr(c, 'lan')[1],
			device: c.get('network', 'lan', 'device') || '', pending: lanPending },
		wan: { proto: c.get('network', 'wan', 'proto') || 'dhcp', ip: c.get('network', 'wan', 'ipaddr') || '',
			mask: c.get('network', 'wan', 'netmask') || '', gateway: c.get('network', 'wan', 'gateway') || '',
			dns: c.get('network', 'wan', 'dns') || [], username: c.get('network', 'wan', 'username') || '',
			device: c.get('network', 'wan', 'device') || '', status: wanStatus() },
		ports: ethernetPorts(),
		dns: { protect: (c.get('netpilot', 'dns', 'protect') || '1') == '1', servers: type(dnsServers) == 'array' ? dnsServers : [dnsServers],
			active: (c.get('netpilot', 'dns', 'saved') || '0') == '1' }
	});
}

function setPassword(pw) {
	let p = fs.popen('/bin/passwd root >/dev/null 2>&1', 'w');
	if (!p) return false;
	p.write(pw + '\n'); p.write(pw + '\n');
	return p.close() == 0;
}

function apply(a) {
	let c = uci.cursor(), sys = systemSection(c), notes = [];
	// Validate everything first; nothing is written unless all of it is acceptable.
	let host = a.hostname || '', tz = a.timezone || '', pw = a.password || '';
	if (host != '' && !valid(host, /^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/, 63)) return reply(false, 'نام دستگاه فقط می‌تواند حروف انگلیسی، عدد و خط تیره باشد.');
	if (tz != '' && ZONES[tz] == null) return reply(false, 'منطقه زمانی پشتیبانی نمی‌شود.');
	if (pw != '' && (length(pw) < 8 || length(pw) > 128 || match(pw, /[\r\n\0]/))) return reply(false, 'رمز عبور باید دست‌کم ۸ کاراکتر باشد.');
	let proto = a.wan_proto || '';
	if (proto != '' && index(['dhcp', 'static', 'pppoe'], proto) < 0) return reply(false, 'نوع اتصال WAN نامعتبر است.');
	if (proto == 'static') {
		if (!ip(a.wan_ip) || !maskOk(a.wan_mask) || !ip(a.wan_gateway)) return reply(false, 'IP، ماسک یا Gateway اینترنت نامعتبر است.');
		let m = ipnum(a.wan_mask);
		if ((ipnum(a.wan_ip) & m) != (ipnum(a.wan_gateway) & m)) return reply(false, 'Gateway باید در همان شبکه IP اینترنت باشد.');
	}
	let dns = filter(split(a.wan_dns || '', /[ ,]+/), x => x != '');
	for (let d in dns) if (!ip(d)) return reply(false, 'آدرس DNS نامعتبر است: ' + d);
	if (proto == 'pppoe' && (!valid(a.pppoe_username, /^[^\r\n'"\\]+$/, 128) || !valid(a.pppoe_password || '', /^[^\r\n]*$/, 128))) return reply(false, 'نام کاربری یا رمز PPPoE نامعتبر است.');
	let lanIp = a.lan_ip || '', lanMask = a.lan_mask || '255.255.255.0';
	let curLan = npAddr(c, 'lan');
	let lanChange = lanIp != '' && (lanIp != curLan[0] || lanMask != curLan[1]);
	if (lanChange) {
		if (!ip(lanIp) || !maskOk(lanMask)) return reply(false, 'IP یا ماسک شبکه داخلی نامعتبر است.');
		let pre = run(['/usr/libexec/netpilot/set-lan-ip.sh', 'preflight', lanIp, lanMask]);
		if (match(pre, /NetPilot LAN:/)) return reply(false, 'تغییر IP شبکه داخلی ممکن نیست: ' + replace(pre, /NetPilot LAN: /g, ''));
	}

	if (sys && host != '') { c.set('system', sys, 'hostname', host); push(notes, 'نام دستگاه'); }
	if (sys && tz != '') { c.set('system', sys, 'zonename', tz); c.set('system', sys, 'timezone', ZONES[tz]); push(notes, 'منطقه زمانی'); }
	if (sys && (host != '' || tz != '')) { c.commit('system'); sh('/etc/init.d/system reload >/dev/null 2>&1'); }
	if (pw != '') { if (!setPassword(pw)) return reply(false, 'تنظیم رمز عبور ناموفق بود.'); push(notes, 'رمز مدیر'); }

	if (proto != '') {
		c.set('network', 'wan', 'proto', proto);
		for (let o in ['ipaddr', 'netmask', 'gateway', 'username', 'password', 'dns']) c.delete('network', 'wan', o);
		if (proto == 'static') {
			c.set('network', 'wan', 'ipaddr', a.wan_ip); c.set('network', 'wan', 'netmask', a.wan_mask); c.set('network', 'wan', 'gateway', a.wan_gateway);
		}
		if (proto == 'pppoe') { c.set('network', 'wan', 'username', a.pppoe_username); c.set('network', 'wan', 'password', a.pppoe_password || ''); }
		if (length(dns)) { c.set('network', 'wan', 'dns', dns); c.set('network', 'wan', 'peerdns', '0'); } else c.delete('network', 'wan', 'peerdns');
		c.commit('network');
		sh('ubus call network reload >/dev/null 2>&1; ifup wan >/dev/null 2>&1');
		push(notes, 'اتصال اینترنت');
	}
	fs.mkdir('/etc/netpilot');
	fs.writefile('/etc/netpilot/setup-done', '' + time() + '\n');

	// The LAN address goes last: the browser loses the panel at the old address.
	if (lanChange) {
		let out = run(['/usr/libexec/netpilot/set-lan-ip.sh', 'start', lanIp, lanMask]);
		if (!match(out, /switching to|nothing to change/)) return reply(false, 'تغییر IP شبکه داخلی انجام نشد: ' + shortOutput(out));
		return reply(true, 'ذخیره شد. پنل به آدرس جدید منتقل می‌شود؛ ظرف ۵ دقیقه از آدرس جدید تأیید کن، وگرنه IP قبلی برمی‌گردد.',
			{ redirect: 'http://' + lanIp + '/cgi-bin/luci/admin/netpilot', lan_pending: lanIp });
	}
	return reply(true, length(notes) ? 'ذخیره شد: ' + join('، ', notes) : 'تغییری لازم نبود.');
}

function confirm() {
	let out = run(['/usr/libexec/netpilot/set-lan-ip.sh', 'confirm']);
	return reply(match(out, /confirmed|no LAN change/) != null, match(out, /confirmed/) ? 'آدرس جدید شبکه داخلی تأیید شد.' : 'تغییری در انتظار تأیید نبود.');
}

function dnsSettings(a) {
	let c = uci.cursor(), servers = [];
	for (let s in split(a.servers || '', /[ ,]+/)) { if (s == '') continue; if (!ip(s)) return reply(false, 'آدرس DNS نامعتبر است: ' + s); push(servers, s); }
	if (!length(servers)) servers = ['1.1.1.1', '9.9.9.9'];
	if (length(servers) > 4) return reply(false, 'حداکثر چهار سرور DNS.');
	if (c.get('netpilot', 'dns') == null) c.set('netpilot', 'dns', 'dns');
	c.set('netpilot', 'dns', 'protect', a.protect ? '1' : '0');
	c.set('netpilot', 'dns', 'server', servers);
	c.commit('netpilot');
	let mode = c.get('netpilot', 'main', 'proxy_mode') || 'off';
	let out = run(['/usr/libexec/netpilot/apply-mode.sh', mode]);
	if (!match(out, /(^|\n)OK:/)) return reply(false, 'تنظیم ذخیره شد ولی اعمال آن ناموفق بود: ' + shortOutput(out));
	return reply(true, a.protect ? 'محافظت DNS فعال است؛ پرس‌وجوهای DNS روتر از داخل تونل ارسال می‌شوند.' : 'محافظت DNS خاموش شد.');
}

// Backup holds NetPilot's own settings only: profiles, keys, lists. Not network/wireless.
function backup() {
	// Staged copy so the dnsmasq binary backup and pending LAN rollback stay out.
	let tmp = '/tmp/np-backup.tar.gz';
	let out = sh("S=$(mktemp -d /tmp/np-bk.XXXXXX) && mkdir -p \"$S/etc/config\" && cp -p /etc/config/netpilot \"$S/etc/config/\" && " +
		"{ [ ! -d /etc/netpilot ] || cp -a /etc/netpilot \"$S/etc/\"; } && rm -rf \"$S/etc/netpilot/dns-engine-backup\" \"$S/etc/netpilot/lan-migration\" && " +
		"cd \"$S\" && umask 077 && tar -czf " + tmp + " etc/config/netpilot $(ls -d etc/netpilot 2>/dev/null) && echo DONE; rm -rf \"$S\"");
	let raw = match(out, /DONE/) ? fs.readfile(tmp) : null;
	fs.unlink(tmp);
	if (raw == null || length(raw) < 30) return reply(false, 'ساخت پشتیبان ناموفق بود.');
	if (length(raw) > 6 * 1024 * 1024) return reply(false, 'حجم پشتیبان بیش از حد مجاز است.');
	let stamp = trim(sh('date +%Y%m%d-%H%M'));
	return reply(true, 'پشتیبان آماده است. این فایل شامل کلیدها و رمزهای VPN است؛ آن را امن نگه دار.',
		{ filename: 'netpilot-backup-' + stamp + '.tar.gz', data: b64enc(raw) });
}

function restore(a) {
	let data = a.data || '';
	if (type(data) != 'string' || length(data) < 40 || length(data) > 8 * 1024 * 1024 || !match(data, /^[A-Za-z0-9+\/=]+$/)) return reply(false, 'فایل پشتیبان نامعتبر است.');
	let raw = b64dec(data);
	if (raw == null) return reply(false, 'فایل پشتیبان نامعتبر است.');
	let tmp = '/tmp/np-restore.tar.gz';
	fs.writefile(tmp, raw);
	// Accept only regular files and directories under NetPilot's own paths.
	let listing = split(sh('tar -tvzf ' + tmp + ' 2>/dev/null'), '\n'), names = split(sh('tar -tzf ' + tmp + ' 2>/dev/null'), '\n');
	if (!length(names) || names[0] == '' || length(listing) != length(names)) { fs.unlink(tmp); return reply(false, 'فایل پشتیبان قابل خواندن نیست.'); }
	let hasConfig = false;
	for (let i = 0; i < length(names); i++) {
		let n = replace(names[i], /^\.\//, ''), kind = substr(listing[i], 0, 1);
		if (kind != '-' && kind != 'd') { fs.unlink(tmp); return reply(false, 'فایل پشتیبان شامل لینک یا فایل خاص است و پذیرفته نشد.'); }
		if (index(n, '..') >= 0 || substr(n, 0, 1) == '/' || !(n == 'etc/config/netpilot' || match(n, /^etc\/netpilot(\/|$)/))) { fs.unlink(tmp); return reply(false, 'فایل پشتیبان شامل مسیر غیرمجاز است: ' + n); }
		if (n == 'etc/config/netpilot') hasConfig = true;
	}
	if (!hasConfig) { fs.unlink(tmp); return reply(false, 'این فایل پشتیبان NetPilot نیست.'); }
	// Keep the current settings so a bad restore can be undone by hand.
	let stamp = trim(sh('date +%Y%m%d-%H%M%S'));
	sh('mkdir -p /etc/netpilot-backup && chmod 700 /etc/netpilot-backup && tar -czf /etc/netpilot-backup/before-restore-' + stamp + '.tar.gz -C / etc/config/netpilot etc/netpilot 2>/dev/null');
	let out = sh('umask 077; tar -xzf ' + tmp + ' -C / 2>&1 && echo RESTORED');
	fs.unlink(tmp);
	if (!match(out, /RESTORED/)) return reply(false, 'بازگردانی ناموفق بود: ' + shortOutput(out));
	sh('chmod 600 /etc/config/netpilot; chmod -R go-rwx /etc/netpilot');
	let mode = uci.cursor().get('netpilot', 'main', 'proxy_mode') || 'off';
	run(['/usr/libexec/netpilot/apply-mode.sh', mode == 'off' ? 'off' : 'blocked']);
	sh('/etc/init.d/netpilot restart >/dev/null 2>&1 &');
	return reply(true, 'تنظیمات بازگردانی شد. نسخه قبلی در /etc/netpilot-backup/before-restore-' + stamp + '.tar.gz نگه داشته شد.');
}

// A quick end-to-end check: each step says what is wrong and what to do.
function health() {
	let c = uci.cursor(), checks = [];
	function add(id, label, ok, detail, fix) { push(checks, { id: id, label: label, ok: ok, detail: detail, fix: ok ? '' : (fix || '') }); }
	let wan = wanStatus();
	add('wan', 'اتصال WAN', wan.up && wan.ip != '', wan.up ? (wan.ip || 'بدون IP') : 'قطع',
		'کابل اینترنت و تنظیمات WAN را بررسی کن.');
	// Round-trip time in ms, or -1 when there is no reply.
	function rtt(host, wait) {
		let m = match(sh('ping -c 1 -W ' + wait + ' ' + q(host) + ' 2>/dev/null'), /time[=<]([0-9.]+) ?ms/);
		return m ? +m[1] : -1;
	}
	let gw = wan.gateway != '' ? rtt(wan.gateway, 2) : -1;
	add('gateway', 'دسترسی به Gateway', gw >= 0, wan.gateway ? (gw >= 0 ? sprintf('%s · %d ms', wan.gateway, gw) : wan.gateway) : 'نامشخص', 'مودم یا روتر بالادستی پاسخ نمی‌دهد.');
	// Traffic the router itself originates uses the main table, so this is the direct path.
	let direct = rtt('1.1.1.1', 3);
	add('internet', 'اینترنت مستقیم', direct >= 0, direct >= 0 ? sprintf('در دسترس · %d ms', direct) : 'بدون پاسخ', 'اینترنت سرویس‌دهنده قطع است یا ICMP مسدود شده.');
	let resolved = sh("nslookup openwrt.org 127.0.0.1 2>/dev/null | awk '/^Address/ && !/#/ {print $NF; exit}'");
	add('dns', 'DNS روتر', resolved != '', resolved || 'پاسخی دریافت نشد', 'سرورهای DNS را در بخش راه‌اندازی بررسی کن.');
	let mode = c.get('netpilot', 'main', 'proxy_mode') || 'off';
	if (mode != 'off') {
		let dev = trim(fs.readfile('/var/run/netpilot-active-device') || '');
		let up = dev != '' && dev != 'np-unavailable' && (+(fs.readfile('/sys/class/net/' + dev + '/flags') || '0') & 1) == 1;
		add('tunnel', 'تونل VPN', mode != 'blocked' && up, mode == 'blocked' ? 'مسدود (fail-closed)' : (up ? dev : 'پایین'),
			'پروفایل فعال را دوباره وصل کن یا پشتیبان failover را بررسی کن.');
		let dnsGuard = (c.get('netpilot', 'dns', 'protect') || '1') == '1';
		add('dnsguard', 'محافظت DNS', dnsGuard, dnsGuard ? 'فعال' : 'خاموش', 'برای جلوگیری از نشت DNS آن را روشن کن.');
	}
	let year = +trim(sh('date +%Y'));
	add('clock', 'ساعت سیستم', year >= 2025, trim(sh("date '+%Y-%m-%d %H:%M'")), 'ساعت نادرست باعث خطای TLS می‌شود؛ NTP را بررسی کن.');
	let free = +trim(sh("df -kP /overlay 2>/dev/null | awk 'NR==2{print $4}'") || '0');
	add('storage', 'فضای ذخیره‌سازی', free == 0 || free > 1024, free ? sprintf('%d کیلوبایت آزاد', free) : 'نامشخص', 'فضای overlay کم است؛ بسته‌های اضافی را حذف کن.');
	let listAge = trim(fs.readfile('/etc/netpilot/iran-updated') || '');
	add('iranlist', 'فهرست IP ایران', fs.access('/etc/netpilot/iran4.txt') == true, listAge || 'نسخه همراه بسته', 'فهرست را از بخش مسیریابی به‌روز کن.');
	add('password', 'رمز مدیر', rootHasPassword(), rootHasPassword() ? 'تنظیم شده' : 'تنظیم نشده', 'از بخش راه‌اندازی رمز مدیر را تنظیم کن.');
	let bad = length(filter(checks, x => !x.ok));
	return reply(true, bad ? sprintf('%d مورد نیاز به بررسی دارد.', bad) : 'همه بررسی‌ها موفق بود.', { checks: checks, time: time() });
}

return { netpilot_setup: {
	state: { call: () => state() },
	apply: { args: { lan_ip: '', lan_mask: '', wan_proto: '', wan_ip: '', wan_mask: '', wan_gateway: '', wan_dns: '', pppoe_username: '', pppoe_password: '', hostname: '', timezone: '', password: '' }, call: req => apply(req.args) },
	confirm: { call: () => confirm() },
	dns: { args: { protect: true, servers: '' }, call: req => dnsSettings(req.args) },
	backup: { call: () => backup() },
	restore: { args: { data: '' }, call: req => restore(req.args) },
	health: { call: () => health() }
} };
