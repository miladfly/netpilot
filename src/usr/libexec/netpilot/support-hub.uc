// NetPilot remote support through the support hub (see docs/remote-support.md).
//
//   ucode support-hub.uc info                    local state (no network)
//   ucode support-hub.uc configure URL TOKEN     save the hub address and enrol token
//   ucode support-hub.uc start SECONDS 0|1       new PIN, open the tunnel (1 = staff skip the login)
//   ucode support-hub.uc stop                    close the tunnel, the hub session and the login session
//   ucode support-hub.uc status                  info plus what the hub sees (tunnel, staff connected)
//   ucode support-hub.uc expire                  stop when the time is up (controller, every 10 s)
//
// Every command prints one JSON object. The device code and key in
// /etc/netpilot/support survive reboots and firmware upgrades; a session lives
// only in /var/run (tmpfs), so a reboot always ends it.
'use strict';
let fs = require('fs');
let uci = require('uci');

const DIR = '/etc/netpilot/support';
const RUN = '/var/run/netpilot-support';
const TUNNEL = '/etc/init.d/netpilot-support-tunnel';
const ALPHABET = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
const LOGIN = 'np_support_login';
const SYS = '/sys';

function out(o) { print(sprintf('%J', o), '\n'); }
function fail(msg) { out({ ok: false, message: msg }); exit(0); }
function q(s) { return "'" + replace('' + s, /'/g, "'\\''") + "'"; }
function sh(cmd) {
	let p = fs.popen(cmd, 'r');
	if (!p) return '';
	let r = p.read('all') || ''; p.close(); return trim(r);
}
function random(n) {
	let f = fs.open('/dev/urandom', 'r');
	let d = f.read(n); f.close();
	return d;
}
function hex(n) { return hexenc(random(n)); }
function readjson(path) { try { return json(fs.readfile(path) || 'null'); } catch (e) { return null; } }
function writefile(path, data) {
	let tmp = path + '.tmp';
	if (!fs.writefile(tmp, data)) return false;
	fs.chmod(tmp, 0o600);
	return fs.rename(tmp, path);
}
function clean(s, max) { return substr(replace('' + (s || ''), /[\x01-\x1f\x7f<>"'&]/g, ''), 0, max); }

function hex2int(h) { let n = 0; for (let i = 0; i < length(h); i++) n = n * 16 + index('0123456789abcdef', substr(h, i, 1)); return n; }

// What identifies this box even after a factory reset or reinstall: the
// firmware UUID on PCs and virtual machines, else the lowest factory MAC of a
// physical network or Wi-Fi interface. Empty when nothing stable is found.
function hardwareSeed() {
	let uuid = lc(trim(fs.readfile(SYS + '/class/dmi/id/product_uuid') || ''));
	if (match(uuid, /^[0-9a-f]{8}-?[0-9a-f]{4}-?[0-9a-f]{4}-?[0-9a-f]{4}-?[0-9a-f]{12}$/) &&
	    !match(uuid, /^[0-]+$/) && !match(uuid, /^[f-]+$/) && uuid != '03000200-0400-0500-0006-000700080009')
		return 'uuid:' + uuid;
	let global = [], local = [];
	let add = function(mac) {
		mac = lc(trim(mac || ''));
		if (!match(mac, /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/) || mac == '00:00:00:00:00:00' || mac == 'ff:ff:ff:ff:ff:ff') return;
		let first = hex2int(substr(mac, 0, 2));
		if (first & 1) return;                        // multicast
		push((first & 2) ? local : global, mac);      // locally administered last
	};
	for (let p in fs.glob(SYS + '/class/net/*') || []) {
		if (!fs.stat(p + '/device')) continue;        // bridges, tunnels, VLANs
		if (trim(fs.readfile(p + '/addr_assign_type') || '0') != '0') continue;  // random or changed MACs
		add(fs.readfile(p + '/address'));
	}
	for (let p in fs.glob(SYS + '/class/ieee80211/*') || []) add(fs.readfile(p + '/macaddress'));
	let macs = length(global) ? global : local;
	return length(macs) ? 'mac:' + sort(macs)[0] : '';
}

function codeFrom(seed) {
	let h = substr(sh('printf %s ' + q('netpilot-device-v1|' + seed) + ' | sha256sum'), 0, 10);
	if (!match(h, /^[0-9a-f]{10}$/)) return '';
	let n = hex2int(h), c = '';
	for (let i = 0; i < 8; i++) { c = substr(ALPHABET, n % 32, 1) + c; n = n / 32; n = n - n % 1; }
	return 'NP-' + substr(c, 0, 4) + '-' + substr(c, 4, 4);
}

// The device code comes from the hardware, so it never changes. The device key
// (the secret that proves to the hub this box owns the code) is random and kept
// across firmware upgrades; after a factory reset the hub asks staff to approve the new key.
function deviceId() {
	let key = trim(fs.readfile(DIR + '/device.key') || '');
	let id = trim(fs.readfile(DIR + '/device.id') || '');
	let hw = codeFrom(hardwareSeed());
	if (hw) id = hw;
	else if (!match(id, /^NP-[0-9A-HJKMNP-TV-Z]{4}-[0-9A-HJKMNP-TV-Z]{4}$/)) {
		let b = random(8), c = '';
		for (let i = 0; i < 8; i++) c += substr(ALPHABET, ord(b, i) % 32, 1);
		id = 'NP-' + substr(c, 0, 4) + '-' + substr(c, 4, 4);
	}
	fs.mkdir('/etc/netpilot'); fs.mkdir(DIR); fs.chmod(DIR, 0o700);
	if (!match(key, /^[0-9a-f]{64}$/)) { key = hex(32); writefile(DIR + '/device.key', key + '\n'); }
	if (trim(fs.readfile(DIR + '/device.id') || '') != id) { writefile(DIR + '/device.id', id + '\n'); fs.chmod(DIR + '/device.id', 0o644); }
	return { id, key, hardware: !!hw };
}

// The hub set in the panel, else the one built into this release
// (tools/build-release.sh with SUPPORT_HUB_URL and SUPPORT_HUB_TOKEN).
function hubConfig() {
	let c = uci.cursor();
	let url = c.get('netpilot', 'support', 'hub_url') || '', token = c.get('netpilot', 'support', 'hub_token') || '';
	if (url && token) return { url, token, preset: false };
	let p = readjson('/usr/share/netpilot/support-hub.json') || {};
	if (type(p.url) == 'string' && type(p.token) == 'string' && match(p.url, /^https:\/\//))
		return { url: p.url, token: p.token, preset: true };
	return { url: '', token: '', preset: false };
}

function session() {
	let s = readjson(RUN + '/session.json');
	return type(s) == 'object' ? s : null;
}

function tunnelRunning() {
	let bus = require('ubus').connect();
	let r = bus ? bus.call('service', 'list', { name: 'netpilot-support-tunnel' }) : null;
	for (let name, inst in r?.['netpilot-support-tunnel']?.instances || {})
		if (inst?.running) return true;
	return false;
}

function info() {
	let d = deviceId(), h = hubConfig(), s = session(), t = time();
	let active = !!(s && s.expires > t);
	return {
		ok: true, device_id: d.id, device_id_hardware: d.hardware, hub_url: h.url, hub_preset: h.preset, configured: !!(h.url && h.token),
		active, expires: active ? s.expires : 0, started: active ? s.started : 0,
		pin: active ? s.pin : '', autologin: active ? !!s.sid : false,
		tunnel: active && tunnelRunning()
	};
}

// POST JSON to the hub. Bodies hold the enrol token and device key, so they go
// through a private temp file, never the command line.
function post(call, body) {
	let h = hubConfig();
	if (!h.url || !h.token) return { ok: false, message: 'سرور پشتیبانی تنظیم نشده است.' };
	body.token = h.token;
	let d = deviceId();
	body.device_id = d.id; body.device_key = d.key;
	fs.mkdir(RUN); fs.chmod(RUN, 0o700);
	let file = RUN + '/req-' + hex(8);
	writefile(file, sprintf('%J', body));
	let url = replace(h.url, /\/+$/, '') + '/api/v1/' + call;
	let cmd = sh('command -v curl') ?
		'curl -fsS -m 15 -H "Content-Type: application/json" --data-binary @' + q(file) + ' ' + q(url) + ' 2>&1' :
		'uclient-fetch -q -T 15 -O - --post-file=' + q(file) + ' ' + q(url) + ' 2>&1';
	let raw = sh(cmd);
	fs.unlink(file);
	let r = null;
	try { r = json(raw); } catch (e) { }
	if (type(r) != 'object')
		return { ok: false, message: 'سرور پشتیبانی پاسخ نداد. اینترنت روتر و آدرس سرور را بررسی کن.', detail: substr(raw, 0, 200) };
	if (!r.ok)
		return { ok: false, rekey: !!r.rekey, message: r.rekey ? 'کلید این روتر عوض شده (مثلاً بعد از reset کارخانه). از پشتیبان بخواه این دستگاه را در سایت پشتیبانی «تأیید» کند، بعد دوباره «شروع جلسه» را بزن.' :
			r.denied ? 'سرور پشتیبانی این روتر را نپذیرفت (کد ثبت نادرست است).' : 'سرور پشتیبانی درخواست را رد کرد: ' + clean(r.error, 120) };
	return r;
}

// LuCI target inside the router: plain HTTP unless uhttpd redirects to HTTPS.
function panelTarget() {
	let c = uci.cursor();
	let https = c.get('uhttpd', 'main', 'listen_https'), http = c.get('uhttpd', 'main', 'listen_http');
	let port = function(list, dflt) {
		for (let a in (type(list) == 'array' ? list : (list ? [list] : []))) {
			let m = match(a, /:([0-9]+)$/);
			if (m) return +m[1];
		}
		return dflt;
	};
	if (https && (c.get('uhttpd', 'main', 'redirect_https') == '1' || !http))
		return { scheme: 'https', port: port(https, 443) };
	return { scheme: 'http', port: port(http, 80) };
}

// A login session for the visiting staff member, made through rpcd with a
// one-shot account that is deleted again right after the login.
function loginSession(seconds) {
	let pw = hex(16);
	let hash = sh('uhttpd -m ' + q(pw) + ' 2>/dev/null');
	if (!match(hash, /^\$[0-9a-z]+\$/)) return '';
	let c = uci.cursor();
	c.set('rpcd', LOGIN, 'login');
	c.set('rpcd', LOGIN, 'username', 'netpilot-support');
	c.set('rpcd', LOGIN, 'password', hash);
	c.set('rpcd', LOGIN, 'read', ['*']);
	c.set('rpcd', LOGIN, 'write', ['*']);
	c.commit('rpcd');
	let sid = '';
	let bus = require('ubus').connect();
	let r = bus ? bus.call('session', 'login', { username: 'netpilot-support', password: pw, timeout: seconds }) : null;
	if (type(r?.ubus_rpc_session) == 'string' && match(r.ubus_rpc_session, /^[0-9a-f]{32}$/)) {
		sid = r.ubus_rpc_session;
		bus.call('session', 'set', { ubus_rpc_session: sid, values: { token: hex(16) } });
	}
	c = uci.cursor();
	c.delete('rpcd', LOGIN);
	c.commit('rpcd');
	return sid;
}

function dropLogin(sid) {
	if (!match(sid || '', /^[0-9a-f]{32}$/)) return;
	let bus = require('ubus').connect();
	if (bus) bus.call('session', 'destroy', { ubus_rpc_session: sid });
}

function stopLocal(s) {
	sh(TUNNEL + ' stop >/dev/null 2>&1');
	if (s) dropLogin(s.sid);
	for (let f in ['session.json', 'tunnel.env', 'id_ed25519', '.ssh/known_hosts']) fs.unlink(RUN + '/' + f);
	let c = uci.cursor();
	if (c.get('rpcd', LOGIN)) { c.delete('rpcd', LOGIN); c.commit('rpcd'); }
}

function start(seconds, autologin) {
	seconds = +seconds;
	if (seconds < 300 || seconds > 86400) fail('مدت جلسه باید بین ۵ دقیقه تا ۲۴ ساعت باشد.');
	let h = hubConfig();
	if (!h.url || !h.token) fail('اول آدرس سرور پشتیبانی و کد ثبت را وارد کن.');
	let old = session();
	if (old) stopLocal(old);
	fs.mkdir(RUN); fs.chmod(RUN, 0o700);
	fs.mkdir(RUN + '/.ssh'); fs.chmod(RUN + '/.ssh', 0o700);
	let keyfile = RUN + '/id_ed25519';
	sh('dropbearkey -t ed25519 -f ' + q(keyfile) + ' >/dev/null 2>&1');
	let pub = '';
	for (let l in split(sh('dropbearkey -y -f ' + q(keyfile) + ' 2>/dev/null'), '\n'))
		if (match(l, /^ssh-ed25519 /)) pub = join(' ', slice(split(trim(l), ' '), 0, 2));
	if (!pub) { stopLocal(null); fail('ساخت کلید SSH ناموفق بود (dropbearkey).'); }

	let rb = random(4);
	let pin = sprintf('%06d', (((ord(rb, 0) << 24) | (ord(rb, 1) << 16) | (ord(rb, 2) << 8) | ord(rb, 3)) & 0x7fffffff) % 1000000);
	let salt = hex(16);
	let digest = substr(sh('printf %s ' + q(salt + ':' + pin) + ' | sha256sum'), 0, 64);
	let target = panelTarget();
	let sid = autologin ? loginSession(seconds) : '';
	let c = uci.cursor();
	let host = '';
	c.foreach('system', 'system', s => { if (!host) host = s.hostname || ''; });
	let r = post('open', {
		pubkey: pub, pin_salt: salt, pin_hash: digest, duration: seconds, sid, scheme: target.scheme,
		name: clean(host, 64), model: clean(trim(fs.readfile('/tmp/sysinfo/model') || ''), 64),
		version: clean(trim(fs.readfile('/usr/share/netpilot/VERSION') || ''), 64)
	});
	if (!r.ok) { dropLogin(sid); stopLocal(null); out(r); return; }
	if (!match(r.ssh_host || '', /^[A-Za-z0-9.-]{1,253}$/) || !match(r.ssh_user || '', /^[a-z_][a-z0-9_-]{0,31}$/) ||
	    +r.ssh_port < 1 || +r.ssh_port > 65535 || +r.port < 1024 || +r.port > 65535 ||
	    !match(r.host_key || '', /^ssh-ed25519 [A-Za-z0-9+\/=]{60,80}$/)) {
		dropLogin(sid); stopLocal(null); fail('پاسخ سرور پشتیبانی ناقص است (کلید میزبان SSH یا پورت).');
	}
	// Pin the hub's SSH host key, learnt over the certificate-checked HTTPS call.
	writefile(RUN + '/.ssh/known_hosts', r.ssh_host + ' ' + r.host_key + '\n');
	writefile(RUN + '/tunnel.env', sprintf("NP_HOST='%s'\nNP_SSH_PORT='%d'\nNP_USER='%s'\nNP_PORT='%d'\nNP_TARGET='%d'\n",
		r.ssh_host, +r.ssh_port, r.ssh_user, +r.port, target.port));
	let now = time();
	writefile(RUN + '/session.json', sprintf('%J', { pin, started: now, expires: now + seconds, sid }));
	sh(TUNNEL + ' start >/dev/null 2>&1');
	sh('logger -t netpilot-support ' + q('Support session opened for ' + seconds / 60 + ' min'));
	out(info());
}

function stop(reason) {
	let s = session();
	if (s) post('close', {});
	stopLocal(s);
	if (s) sh('logger -t netpilot-support ' + q('Support session closed (' + reason + ')'));
	out(info());
}

let cmd = ARGV[0] || 'info';
if (cmd == 'info') out(info());
else if (cmd == 'configure') {
	let url = ARGV[1] || '', token = ARGV[2] || '';
	let insecure = getenv('NP_SUPPORT_ALLOW_HTTP') == '1';
	if (url != '' && !match(url, insecure ? /^https?:\/\/[A-Za-z0-9.-]{1,253}(:[0-9]{1,5})?\/?$/ : /^https:\/\/[A-Za-z0-9.-]{1,253}(:[0-9]{1,5})?\/?$/))
		fail('آدرس سرور باید مثل https://support.example.com باشد.');
	if (url != '' && !match(token, /^[A-Za-z0-9_-]{24,128}$/))
		fail('کد ثبت سرور (enrol token) نامعتبر است.');
	let c = uci.cursor();
	if (!c.get('netpilot', 'support')) c.set('netpilot', 'support', 'support');
	c.set('netpilot', 'support', 'hub_url', replace(url, /\/+$/, ''));
	c.set('netpilot', 'support', 'hub_token', token);
	c.commit('netpilot');
	out(info());
}
else if (cmd == 'start') start(ARGV[1], ARGV[2] == '1');
else if (cmd == 'stop') stop('by customer');
else if (cmd == 'expire') {
	let s = session();
	if (s && s.expires <= time()) stop('time is up');
	else out({ ok: true });
}
else if (cmd == 'status') {
	let i = info();
	if (i.active) {
		let r = post('status', {});
		if (r.ok) { i.hub = { tunnel: !!r.tunnel, viewers: r.viewers || [], locked: !!r.locked, active: !!r.active }; }
		else i.hub_error = r.message;
		// The hub no longer knows this session (expired there or hub restarted): end it here too.
		if (r.ok && !r.active) { stopLocal(session()); i = info(); i.message = 'جلسه در سرور پشتیبانی بسته شده بود.'; }
	}
	out(i);
}
else fail('unknown command');
