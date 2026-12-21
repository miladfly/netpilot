#!/usr/bin/env python3
"""NetPilot support hub.

A small self-hosted relay that lets support staff open a customer's NetPilot
panel with the router's device code and a one-time PIN.

How it fits together:
  * The router calls the device API (POST /api/v1/open) over HTTPS with its
    device code, a one-time PIN hash and a fresh SSH public key. The hub
    assigns the router a fixed local port and allows that key, for that port
    only, in the authorized_keys file of the restricted SSH account.
  * The router then opens an outbound reverse SSH tunnel (dropbear) that
    publishes its own web panel on 127.0.0.1:<port> of the hub. Nothing on the
    customer's side is opened to the internet.
  * Staff sign in to the portal, enter device code + PIN, and get a one-time
    ticket for the proxy origin (a separate port or host), which forwards their
    browser to the router's panel through the tunnel.

Only the Python standard library is used.

    netpilot-hub.py init                   write a config with a random enrol token
    netpilot-hub.py adduser NAME           add or reset a staff account
    netpilot-hub.py deluser NAME
    netpilot-hub.py serve                  run the portal and proxy
All commands take --config PATH (default /etc/netpilot-hub/config.json).
"""
import argparse
import getpass
import hashlib
import hmac
import html
import http.client
import http.server
import json
import os
import re
import secrets
import socket
import socketserver
import ssl
import sys
import threading
import time
import urllib.parse

VERSION = "1.0.0"
DEFAULT_CONFIG = "/etc/netpilot-hub/config.json"
DEFAULTS = {
    "portal_listen": "127.0.0.1:8080",
    "proxy_listen": "127.0.0.1:8081",
    "public_url": "https://support.example.com",
    "proxy_url": "https://support.example.com:8443",
    "ssh_host": "support.example.com",
    "ssh_port": 22,
    "ssh_user": "npsupport",
    "enroll_token": "",
    "port_min": 20000,
    "port_max": 29999,
    "data_dir": "/var/lib/netpilot-hub",
    "authorized_keys": "/var/lib/netpilot-hub/authorized_keys",
    "host_key_file": "/etc/ssh/ssh_host_ed25519_key.pub",
    "trust_forwarded_for": True,
    "tls_cert": "",
    "tls_key": "",
}
DEVICE_RE = re.compile(r"^NP-[0-9A-HJKMNP-TV-Z]{4}-[0-9A-HJKMNP-TV-Z]{4}$")
HEX64 = re.compile(r"^[0-9a-f]{64}$")
HEX32 = re.compile(r"^[0-9a-f]{32}$")
PUBKEY_RE = re.compile(r"^ssh-ed25519 [A-Za-z0-9+/]{68}$")
TEXT_RE = re.compile(r"^[^\x00-\x1f\x7f<>\"'&]{0,64}$")
USER_RE = re.compile(r"^[a-z][a-z0-9_.-]{1,31}$")
PIN_TRIES = 5
STAFF_TTL = 12 * 3600
TICKET_TTL = 60
HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te",
       "trailer", "transfer-encoding", "upgrade", "accept-encoding", "host", "content-length"}
PANEL_PATH = "/cgi-bin/luci/admin/netpilot/console"


def now():
    return int(time.time())


def normalize_code(text):
    """Accept 'np4k7q92xm', 'NP-4K7Q-92XM', Persian digits, O/I/L typos."""
    text = (text or "").translate(str.maketrans("۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩", "01234567890123456789"))
    text = re.sub(r"[^0-9A-Za-z]", "", text).upper()
    if text.startswith("NP"):
        text = text[2:]
    text = text.translate(str.maketrans("OIL", "011"))
    if len(text) != 8:
        return ""
    code = "NP-%s-%s" % (text[:4], text[4:])
    return code if DEVICE_RE.match(code) else ""


def normalize_pin(text):
    text = (text or "").translate(str.maketrans("۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩", "01234567890123456789"))
    text = re.sub(r"\s", "", text)
    return text if re.match(r"^[0-9]{6}$", text) else ""


def pin_hash(salt, pin):
    return hashlib.sha256((salt + ":" + pin).encode()).hexdigest()


def password_hash(password, salt=None, rounds=200000):
    salt = salt or secrets.token_hex(16)
    digest = hashlib.pbkdf2_hmac("sha256", password.encode(), bytes.fromhex(salt), rounds).hex()
    return {"salt": salt, "rounds": rounds, "hash": digest}


def password_ok(record, password):
    if not record:
        password_hash(password)  # same cost for unknown users
        return False
    calc = password_hash(password, record["salt"], record["rounds"])["hash"]
    return hmac.compare_digest(calc, record["hash"])


def write_json(path, data, mode=0o600):
    tmp = path + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    with os.fdopen(fd, "w") as f:
        json.dump(data, f, indent=1, sort_keys=True)
    os.replace(tmp, path)


def read_json(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def load_config(path):
    cfg = dict(DEFAULTS)
    cfg.update(read_json(path, {}))
    if not cfg.get("enroll_token") or len(cfg["enroll_token"]) < 24:
        raise SystemExit("config: enroll_token is missing or shorter than 24 characters (run init)")
    return cfg


class RekeyNeeded(PermissionError):
    """A known device code came back with a different device key."""


class Hub:
    """All shared state. Every access goes through self.lock."""

    def __init__(self, cfg):
        self.cfg = cfg
        self.lock = threading.RLock()
        os.makedirs(cfg["data_dir"], mode=0o700, exist_ok=True)
        self.state_file = os.path.join(cfg["data_dir"], "devices.json")
        self.users_file = os.path.join(cfg["data_dir"], "users.json")
        self.audit_file = os.path.join(cfg["data_dir"], "audit.log")
        self.devices = read_json(self.state_file, {})
        self.staff = {}      # token -> {user, expires, csrf}
        self.tickets = {}    # ticket -> {device, user, opened, expires}
        self.viewers = {}    # proxy token -> {device, user, opened, since, expires}
        self.login_fail = {}  # ip -> [timestamps]
        self.host_key = ""
        try:
            with open(cfg["host_key_file"]) as f:
                self.host_key = " ".join(f.read().split()[:2])
        except OSError:
            pass
        self.write_keys()

    # ---------- persistence ----------
    def save(self):
        write_json(self.state_file, self.devices)

    def users(self):
        return read_json(self.users_file, {})

    def audit(self, event, device="", user="", ip="", detail=""):
        line = json.dumps({"t": now(), "event": event, "device": device, "user": user,
                           "ip": ip, "detail": detail}, ensure_ascii=False)
        with self.lock, open(self.audit_file, "a") as f:
            f.write(line + "\n")

    def audit_tail(self, count=200):
        try:
            with open(self.audit_file) as f:
                lines = f.readlines()[-count:]
        except OSError:
            return []
        out = []
        for line in reversed(lines):
            try:
                out.append(json.loads(line))
            except ValueError:
                pass
        return out

    def write_keys(self):
        """authorized_keys holds only routers with a live session, one port each."""
        lines = []
        t = now()
        for code, dev in sorted(self.devices.items()):
            s = dev.get("session")
            if s and s["expires"] > t and PUBKEY_RE.match(dev.get("pubkey", "")):
                lines.append('restrict,port-forwarding,permitlisten="127.0.0.1:%d" %s np:%s'
                             % (dev["port"], dev["pubkey"], code))
        path = self.cfg["authorized_keys"]
        tmp = path + ".tmp"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            f.write("\n".join(lines) + ("\n" if lines else ""))
        os.replace(tmp, path)

    # ---------- devices ----------
    def free_port(self):
        used = {d.get("port") for d in self.devices.values()}
        for port in range(int(self.cfg["port_min"]), int(self.cfg["port_max"]) + 1):
            if port not in used:
                return port
        raise ValueError("no free tunnel port")

    def device_auth(self, body, opening=False, ip=""):
        if not hmac.compare_digest(str(body.get("token", "")), self.cfg["enroll_token"]):
            raise PermissionError("bad enrol token")
        code = str(body.get("device_id", ""))
        key = str(body.get("device_key", ""))
        if not DEVICE_RE.match(code) or not HEX64.match(key):
            raise ValueError("bad device id or key")
        key_hash = hashlib.sha256(key.encode()).hexdigest()
        dev = self.devices.get(code)
        if dev and not hmac.compare_digest(dev["key_hash"], key_hash):
            if opening:
                # Same hardware code, new key: usually a factory reset. Staff decide.
                pending = dev.get("pending_key") or {}
                if pending.get("key_hash") != key_hash:
                    dev["pending_key"] = {"key_hash": key_hash, "seen": now(), "ip": ip,
                                          "name": str(body.get("name", ""))[:64] if TEXT_RE.match(str(body.get("name", ""))[:64]) else ""}
                    self.save()
                    self.audit("rekey-requested", code, "", ip)
                raise RekeyNeeded("device key changed; waiting for staff approval")
            raise PermissionError("device key does not match this device code")
        return code, key_hash, dev

    def api_open(self, body, ip):
        with self.lock:
            code, key_hash, dev = self.device_auth(body, opening=True, ip=ip)
            pub = " ".join(str(body.get("pubkey", "")).split()[:2])
            salt, digest = str(body.get("pin_salt", "")), str(body.get("pin_hash", ""))
            sid = str(body.get("sid", ""))
            scheme = body.get("scheme", "http")
            duration = int(body.get("duration", 3600))
            if not PUBKEY_RE.match(pub) or not HEX32.match(salt) or not HEX64.match(digest):
                raise ValueError("bad key or PIN hash")
            if sid and not HEX32.match(sid):
                raise ValueError("bad session id")
            if scheme not in ("http", "https") or not 300 <= duration <= 86400:
                raise ValueError("bad scheme or duration")
            meta = {k: str(body.get(k, ""))[:64] for k in ("name", "model", "version")}
            for v in meta.values():
                if not TEXT_RE.match(v):
                    raise ValueError("bad device description")
            if not dev:
                dev = {"key_hash": key_hash, "port": self.free_port(), "first_seen": now()}
                self.devices[code] = dev
            dev.update(meta)
            dev["pubkey"] = pub
            dev["last_seen"] = now()
            dev["session"] = {"pin_salt": salt, "pin_hash": digest, "sid": sid, "scheme": scheme,
                              "opened": now(), "expires": now() + duration, "failures": 0}
            self.drop_viewers(code)
            self.save()
            self.write_keys()
            self.audit("session-open", code, "", ip, "%d min" % (duration // 60))
            return {"ok": True, "ssh_host": self.cfg["ssh_host"], "ssh_port": int(self.cfg["ssh_port"]),
                    "ssh_user": self.cfg["ssh_user"], "port": dev["port"], "host_key": self.host_key,
                    "expires": dev["session"]["expires"]}

    def api_close(self, body, ip):
        with self.lock:
            code, _, dev = self.device_auth(body)
            if dev and dev.pop("session", None):
                self.drop_viewers(code)
                self.save()
                self.write_keys()
                self.audit("session-close", code, "", ip, "by router")
            return {"ok": True}

    def api_status(self, body, ip):
        with self.lock:
            code, _, dev = self.device_auth(body)
            s = (dev or {}).get("session")
            if not s or s["expires"] <= now():
                return {"ok": True, "active": False}
            viewers = [{"user": v["user"], "since": v["since"]}
                       for v in self.viewers.values() if v["device"] == code]
            return {"ok": True, "active": True, "expires": s["expires"], "locked": s["failures"] >= PIN_TRIES,
                    "tunnel": self.tunnel_up(dev["port"]), "viewers": viewers}

    def tunnel_up(self, port):
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.4):
                return True
        except OSError:
            return False

    def drop_viewers(self, code):
        for token in [t for t, v in self.viewers.items() if v["device"] == code]:
            del self.viewers[token]

    def sweep(self):
        with self.lock:
            t = now()
            changed = False
            for code, dev in self.devices.items():
                s = dev.get("session")
                if s and s["expires"] <= t:
                    dev.pop("session")
                    self.drop_viewers(code)
                    self.audit("session-expired", code)
                    changed = True
            for table in (self.staff, self.tickets, self.viewers):
                for k in [k for k, v in table.items() if v["expires"] <= t]:
                    del table[k]
            if changed:
                self.save()
                self.write_keys()

    # ---------- staff ----------
    def login(self, user, password, ip):
        with self.lock:
            fails = [x for x in self.login_fail.get(ip, []) if x > now() - 900]
            self.login_fail[ip] = fails
            if len(fails) >= 10:
                return None, "تلاش‌های ناموفق زیاد است؛ ۱۵ دقیقه بعد دوباره امتحان کن."
        if not password_ok(self.users().get(user), password):
            with self.lock:
                self.login_fail.setdefault(ip, []).append(now())
            self.audit("login-failed", "", user[:32], ip)
            return None, "نام کاربری یا رمز درست نیست."
        token = secrets.token_urlsafe(32)
        with self.lock:
            self.staff[token] = {"user": user, "expires": now() + STAFF_TTL, "csrf": secrets.token_urlsafe(24)}
        self.audit("login", "", user, ip)
        return token, ""

    def connect(self, staff, code, pin, ip):
        with self.lock:
            dev = self.devices.get(code)
            s = (dev or {}).get("session")
            if not s or s["expires"] <= now():
                return None, "برای این کد جلسه پشتیبانی فعالی نیست. از مشتری بخواه «شروع جلسه» را بزند."
            if s["failures"] >= PIN_TRIES:
                return None, "PIN چند بار اشتباه وارد شد و جلسه قفل شد. مشتری باید جلسه را دوباره شروع کند."
            if not hmac.compare_digest(pin_hash(s["pin_salt"], pin), s["pin_hash"]):
                s["failures"] += 1
                self.save()
                self.audit("pin-failed", code, staff["user"], ip)
                left = PIN_TRIES - s["failures"]
                return None, "PIN درست نیست." + (" %d تلاش دیگر مانده." % left if left > 0 else " جلسه قفل شد.")
            if not self.tunnel_up(dev["port"]):
                return None, "PIN درست است ولی روتر هنوز به سرور وصل نشده. چند ثانیه بعد دوباره امتحان کن."
            ticket = secrets.token_urlsafe(32)
            self.tickets[ticket] = {"device": code, "user": staff["user"], "opened": s["opened"],
                                    "expires": now() + TICKET_TTL}
            return ticket, ""

    def rekey(self, code, approve, user, ip):
        with self.lock:
            dev = self.devices.get(code)
            pending = (dev or {}).pop("pending_key", None)
            if not pending:
                return
            if approve:
                dev["key_hash"] = pending["key_hash"]
                dev.pop("session", None)
                self.drop_viewers(code)
                self.write_keys()
            self.save()
            self.audit("rekey-approved" if approve else "rekey-rejected", code, user, ip)

    def forget(self, code, user, ip):
        with self.lock:
            if self.devices.pop(code, None) is not None:
                self.drop_viewers(code)
                self.save()
                self.write_keys()
                self.audit("forget", code, user, ip)

    def enter(self, ticket):
        with self.lock:
            t = self.tickets.pop(ticket, None)
            if not t or t["expires"] <= now():
                return None
            dev = self.devices.get(t["device"])
            s = (dev or {}).get("session")
            if not s or s["opened"] != t["opened"]:
                return None
            token = secrets.token_urlsafe(32)
            self.viewers[token] = {"device": t["device"], "user": t["user"], "opened": t["opened"],
                                   "since": now(), "expires": s["expires"]}
            return token

    def viewer(self, token):
        """The viewer and its router, if the router's session is still the same one."""
        with self.lock:
            v = self.viewers.get(token or "")
            if not v:
                return None, None
            dev = self.devices.get(v["device"])
            s = (dev or {}).get("session")
            if not s or s["opened"] != v["opened"] or s["expires"] <= now():
                self.viewers.pop(token, None)
                return None, None
            return v, {"port": dev["port"], "sid": s["sid"], "scheme": s["scheme"], "expires": s["expires"]}


# ---------------------------------------------------------------- HTML
CSS = """
*{box-sizing:border-box}body{margin:0;font:15px/1.7 Vazirmatn,Tahoma,system-ui,sans-serif;color:#1e1b4b;
background:linear-gradient(160deg,#eef2ff,#f5f3ff 45%,#fdf4ff);min-height:100vh}
a{color:#4f46e5}.wrap{max-width:1080px;margin:0 auto;padding:28px 20px}
.top{display:flex;align-items:center;justify-content:space-between;gap:12px;margin-bottom:22px}
.brand{display:flex;align-items:center;gap:10px;font-weight:800;font-size:18px}
.logo{width:38px;height:38px;border-radius:12px;background:linear-gradient(135deg,#6366f1,#7c3aed);
color:#fff;display:grid;place-items:center;font-size:18px}
.card{background:rgba(255,255,255,.86);border:1px solid #e0e7ff;border-radius:22px;padding:22px;
box-shadow:0 10px 30px -18px rgba(79,70,229,.35);margin-bottom:18px}
.hero{background:linear-gradient(135deg,#6366f1,#7c3aed);color:#fff;border:0}
.hero h1{margin:0 0 4px;font-size:22px}.hero p{margin:0 0 16px;opacity:.85}
.row{display:flex;gap:10px;flex-wrap:wrap;align-items:flex-end}
label{display:block;font-size:13px;font-weight:600;margin-bottom:4px}
input{font:inherit;padding:11px 14px;border-radius:14px;border:1px solid #c7d2fe;background:#fff;color:#1e1b4b;width:100%}
.code{direction:ltr;letter-spacing:.12em;font-family:ui-monospace,Consolas,monospace;font-weight:700;text-transform:uppercase}
.hero input{border:0}.grow{flex:1;min-width:180px}
button,.btn{font:inherit;font-weight:700;border:0;border-radius:14px;padding:11px 18px;cursor:pointer;
background:#1e1b4b;color:#fff;text-decoration:none;display:inline-block}
.hero button{background:#fff;color:#4f46e5}.light{background:#eef2ff;color:#4338ca}.danger{background:#fee2e2;color:#b91c1c}
.small{padding:6px 12px;font-size:13px;border-radius:10px}
.msg{padding:12px 16px;border-radius:14px;margin-bottom:16px;font-weight:600}
.err{background:#fee2e2;color:#991b1b}.ok{background:#dcfce7;color:#166534}
table{width:100%;border-collapse:collapse}th,td{text-align:right;padding:10px 8px;border-bottom:1px solid #eef2ff;font-size:14px}
th{color:#6b7280;font-weight:600;font-size:12px}.ltr{direction:ltr;unicode-bidi:isolate}
.pill{display:inline-block;padding:2px 10px;border-radius:99px;font-size:12px;font-weight:700}
.on{background:#dcfce7;color:#166534}.wait{background:#fef3c7;color:#92400e}.off{background:#f3f4f6;color:#6b7280}
.muted{color:#6b7280;font-size:13px}h2{font-size:17px;margin:0 0 12px}
.login{max-width:380px;margin:9vh auto}.login .card{padding:28px}.login input{margin-bottom:12px}
.login button{width:100%}details summary{cursor:pointer;font-weight:700}
@media(max-width:640px){th:nth-child(3),td:nth-child(3),th:nth-child(4),td:nth-child(4){display:none}}
"""


def page(title, body):
    return ("<!doctype html><html lang='fa' dir='rtl'><head><meta charset='utf-8'>"
            "<meta name='viewport' content='width=device-width,initial-scale=1'>"
            "<title>%s</title><style>%s</style></head><body>%s</body></html>"
            % (html.escape(title), CSS, body)).encode()


def esc(value):
    return html.escape(str(value), quote=True)


def fa_digits(text):
    return str(text).translate(str.maketrans("0123456789", "۰۱۲۳۴۵۶۷۸۹"))


def remaining(seconds):
    minutes = max(1, (max(0, int(seconds)) + 59) // 60)
    hours, minutes = divmod(minutes, 60)
    parts = (["%d ساعت" % hours] if hours else []) + (["%d دقیقه" % minutes] if minutes else [])
    return fa_digits(" و ".join(parts))


def when(t):
    return time.strftime("%Y-%m-%d %H:%M", time.localtime(t)) if t else "—"


# ---------------------------------------------------------------- servers
class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class Base(http.server.BaseHTTPRequestHandler):
    server_version = "NetPilotHub/" + VERSION
    sys_version = ""
    hub = None

    def log_message(self, fmt, *args):  # quiet; audit.log holds what matters
        pass

    def client_ip(self):
        ip = self.client_address[0]
        if self.hub.cfg.get("trust_forwarded_for") and ip in ("127.0.0.1", "::1"):
            fwd = self.headers.get("X-Forwarded-For", "")
            if fwd:
                ip = fwd.split(",")[-1].strip()[:45]
        return ip

    def cookies(self):
        out = {}
        for part in self.headers.get("Cookie", "").split(";"):
            if "=" in part:
                k, v = part.split("=", 1)
                out[k.strip()] = v.strip()
        return out

    def secure(self, url_key):
        return self.hub.cfg[url_key].startswith("https://")

    def send(self, code, body=b"", ctype="text/html; charset=utf-8", headers=()):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def redirect(self, location, headers=()):
        self.send(303, b"", headers=[("Location", location)] + list(headers))

    def read_body(self, limit=65536):
        length = int(self.headers.get("Content-Length") or 0)
        if length > limit:
            raise ValueError("body too large")
        return self.rfile.read(length) if length else b""


class Portal(Base):
    """Staff portal and the routers' device API."""

    def headers_html(self):
        return [("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self' "
                 + self.hub.cfg["proxy_url"] + "; frame-ancestors 'none'; base-uri 'none'"),
                ("X-Frame-Options", "DENY")]

    def staff(self):
        token = self.cookies().get("nphub_staff", "")
        with self.hub.lock:
            s = self.hub.staff.get(token)
            if s and s["expires"] > now():
                return s
        return None

    def form(self):
        return {k: v[0] for k, v in urllib.parse.parse_qs(self.read_body().decode("utf-8", "replace")).items()}

    def html(self, title, body, code=200):
        self.send(code, page(title, body), headers=self.headers_html())

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == "/healthz":
            return self.send(200, b"ok\n", "text/plain")
        staff = self.staff()
        if not staff:
            return self.login_page()
        if path == "/":
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
            return self.dashboard(staff, q.get("code", [""])[0], q.get("err", [""])[0])
        if path == "/audit":
            return self.audit_page(staff)
        self.html("پیدا نشد", "<div class='wrap'><div class='card'>صفحه پیدا نشد.</div></div>", 404)

    def do_HEAD(self):
        self.do_GET()

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path).path
        try:
            if path.startswith("/api/v1/"):
                return self.device_api(path[8:])
            if path == "/login":
                return self.do_login()
            staff = self.staff()
            f = self.form()
            if not staff or not hmac.compare_digest(f.get("csrf", ""), staff["csrf"]):
                return self.redirect("/")
            if path == "/logout":
                with self.hub.lock:
                    self.hub.staff.pop(self.cookies().get("nphub_staff", ""), None)
                return self.redirect("/", [("Set-Cookie", "nphub_staff=; Max-Age=0; Path=/; HttpOnly")])
            if path == "/connect":
                return self.do_connect(staff, f)
            if path in ("/rekey/approve", "/rekey/reject"):
                code = normalize_code(f.get("code"))
                if code:
                    self.hub.rekey(code, path.endswith("approve"), staff["user"], self.client_ip())
                return self.redirect("/")
            if path == "/forget":
                code = normalize_code(f.get("code"))
                if code:
                    self.hub.forget(code, staff["user"], self.client_ip())
                return self.redirect("/")
        except (ValueError, UnicodeError):
            return self.send(400, b"bad request\n", "text/plain")
        self.send(404, b"not found\n", "text/plain")

    def device_api(self, name):
        try:
            body = json.loads(self.read_body() or b"{}")
            if not isinstance(body, dict):
                raise ValueError("JSON object expected")
            fn = {"open": self.hub.api_open, "close": self.hub.api_close, "status": self.hub.api_status}.get(name)
            if not fn:
                return self.send(404, b'{"ok":false,"error":"unknown call"}', "application/json")
            out, code = fn(body, self.client_ip()), 200
        except RekeyNeeded as e:
            out, code = {"ok": False, "error": str(e), "rekey": True}, 200
        except PermissionError as e:
            out, code = {"ok": False, "error": str(e), "denied": True}, 200
        except (ValueError, TypeError) as e:
            out, code = {"ok": False, "error": str(e)}, 200
        # Always 200: uclient-fetch on the router drops the body of error responses.
        self.send(code, json.dumps(out).encode(), "application/json")

    def login_page(self, error=""):
        msg = "<div class='msg err'>%s</div>" % esc(error) if error else ""
        self.html("ورود پشتیبانی NetPilot", """
<div class='login'><div class='brand' style='justify-content:center;margin-bottom:18px'><span class='logo'>⌁</span>
پشتیبانی NetPilot</div><div class='card'>%s<form method='post' action='/login'>
<label>نام کاربری</label><input name='user' autocomplete='username' required autofocus>
<label>رمز</label><input name='password' type='password' autocomplete='current-password' required>
<button>ورود</button></form></div></div>""" % msg)

    def do_login(self):
        f = self.form()
        token, error = self.hub.login(f.get("user", "")[:32], f.get("password", "")[:256], self.client_ip())
        if not token:
            return self.login_page(error)
        flags = "; Secure" if self.secure("public_url") else ""
        self.redirect("/", [("Set-Cookie", "nphub_staff=%s; Path=/; HttpOnly; SameSite=Strict%s" % (token, flags))])

    def do_connect(self, staff, f):
        code, pin = normalize_code(f.get("code")), normalize_pin(f.get("pin"))
        if not code or not pin:
            return self.redirect("/?" + urllib.parse.urlencode(
                {"code": f.get("code", "")[:20], "err": "کد دستگاه (مثل NP-4K7Q-92XM) و PIN شش‌رقمی را کامل وارد کن."}))
        ticket, error = self.hub.connect(staff, code, pin, self.client_ip())
        if not ticket:
            return self.redirect("/?" + urllib.parse.urlencode({"code": code, "err": error}))
        self.redirect(self.hub.cfg["proxy_url"].rstrip("/") + "/__nphub/enter?t=" + ticket)

    def topbar(self, staff):
        return """<div class='top'><div class='brand'><span class='logo'>⌁</span>پشتیبانی NetPilot</div>
<div class='row'><span class='muted'>%s</span><a class='btn light small' href='/'>دستگاه‌ها</a>
<a class='btn light small' href='/audit'>گزارش</a><form method='post' action='/logout' style='margin:0'>
<input type='hidden' name='csrf' value='%s'><button class='small danger'>خروج</button></form></div></div>""" % (
            esc(staff["user"]), esc(staff["csrf"]))

    def dashboard(self, staff, code, error):
        hub = self.hub
        with hub.lock:
            devs = {k: dict(v, session=dict(v["session"]) if v.get("session") else None) for k, v in hub.devices.items()}
            viewers = list(hub.viewers.values())
        t = now()
        active, idle = [], []
        for c, d in sorted(devs.items(), key=lambda kv: -kv[1].get("last_seen", 0)):
            (active if d["session"] and d["session"]["expires"] > t else idle).append((c, d))
        rows = ""
        for c, d in active:
            s = d["session"]
            up = hub.tunnel_up(d["port"])
            who = ", ".join(sorted({v["user"] for v in viewers if v["device"] == c}))
            state = ("<span class='pill wait'>قفل (PIN اشتباه)</span>" if s["failures"] >= PIN_TRIES else
                     "<span class='pill on'>آنلاین</span>" if up else "<span class='pill wait'>در انتظار تونل</span>")
            rows += ("<tr><td><a class='code ltr' href='/?code=%s'>%s</a><div class='muted'>%s</div></td><td>%s</td>"
                     "<td>%s<div class='muted ltr'>%s</div></td><td>%s</td><td>%s</td></tr>") % (
                esc(c), esc(c), esc(d.get("name") or ""), state, esc(d.get("model") or "—"), esc(d.get("version") or ""),
                remaining(s["expires"] - t), esc(who) or "—")
        table = ("<table><tr><th>دستگاه</th><th>وضعیت</th><th>مدل</th><th>زمان باقی‌مانده</th><th>پشتیبان وصل</th></tr>%s</table>"
                 % rows) if rows else "<p class='muted'>هیچ مشتری‌ای الان جلسه پشتیبانی باز نکرده است.</p>"
        known = "".join(
            "<tr><td class='code ltr'>%s</td><td>%s</td><td>%s</td><td class='ltr'>%s</td><td><form method='post' action='/forget'"
            " style='margin:0'><input type='hidden' name='csrf' value='%s'><input type='hidden' name='code' value='%s'>"
            "<button class='small light'>حذف</button></form></td></tr>" % (
                esc(c), esc(d.get("name") or "—"), esc(d.get("model") or "—"), esc(when(d.get("last_seen"))),
                esc(staff["csrf"]), esc(c)) for c, d in idle)
        pend = ""
        for c, d in sorted(devs.items()):
            pk = d.get("pending_key")
            if pk:
                pend += ("<tr><td class='code ltr'>%s</td><td>%s</td><td class='ltr'>%s</td><td class='ltr'>%s</td><td class='row'>%s%s</td></tr>") % (
                    esc(c), esc(pk.get("name") or d.get("name") or "—"), esc(when(pk.get("seen"))), esc(pk.get("ip") or ""),
                    "".join("<form method='post' action='/rekey/%s' style='margin:0'><input type='hidden' name='csrf' value='%s'>"
                            "<input type='hidden' name='code' value='%s'><button class='small %s'>%s</button></form>"
                            % (act, esc(staff["csrf"]), esc(c), cls, label)
                            for act, cls, label in (("approve", "", "تأیید"), ("reject", "danger", "رد"))), "")
        pending_card = ("<div class='card' style='border-color:#fde68a;background:#fffbeb'><h2>منتظر تأیید</h2><p class='muted'>"
                        "این روترها با کدی آمده‌اند که قبلاً ثبت شده، ولی کلیدشان عوض شده؛ معمولاً یعنی روتر reset کارخانه یا دوباره نصب شده. "
                        "فقط اگر مشتری الان با شما در تماس است و همین را می‌گوید، تأیید کنید.</p>"
                        "<table><tr><th>کد</th><th>نام</th><th>زمان</th><th>IP</th><th></th></tr>%s</table></div>" % pend) if pend else ""
        err = "<div class='msg err'>%s</div>" % esc(error) if error else ""
        body = """<div class='wrap'>%s%s
<div class='card hero'><h1>اتصال به روتر مشتری</h1><p>مشتری در پنل NetPilot بخش «پشتیبانی از راه دور» را باز می‌کند،
«شروع جلسه» را می‌زند و کد دستگاه و PIN را برایت می‌خواند.</p>
<form method='post' action='/connect' class='row' autocomplete='off'><input type='hidden' name='csrf' value='%s'>
<div class='grow'><label>کد دستگاه</label><input class='code' name='code' value='%s' placeholder='NP-XXXX-XXXX' required></div>
<div style='width:170px'><label>PIN</label><input class='code' name='pin' inputmode='numeric' maxlength='7' placeholder='000000' required></div>
<button>اتصال به پنل</button></form></div>
%s<div class='card'><h2>جلسه‌های باز</h2>%s</div>
<div class='card'><details><summary>دستگاه‌های شناخته‌شده (%d)</summary><p class='muted'>این روترها قبلاً جلسه باز کرده‌اند.
حذف فقط پیوند کد دستگاه با کلید آن را پاک می‌کند (مثلاً بعد از تعویض روتر).</p>
<table><tr><th>کد</th><th>نام</th><th>مدل</th><th>آخرین بار</th><th></th></tr>%s</table></details></div>
<p class='muted'>NetPilot Hub %s</p></div>""" % (
            self.topbar(staff), err, esc(staff["csrf"]), esc(code), pending_card, table, len(idle), known, VERSION)
        self.html("پشتیبانی NetPilot", body)

    def audit_page(self, staff):
        names = {"login": "ورود پشتیبان", "login-failed": "ورود ناموفق", "session-open": "شروع جلسه توسط مشتری",
                 "session-close": "پایان جلسه توسط مشتری", "session-expired": "پایان زمان جلسه",
                 "pin-failed": "PIN اشتباه", "viewer-enter": "ورود به پنل مشتری", "viewer-end": "خروج از پنل مشتری",
                 "forget": "حذف دستگاه", "rekey-requested": "کلید جدید (منتظر تأیید)",
                 "rekey-approved": "تأیید کلید جدید", "rekey-rejected": "رد کلید جدید"}
        rows = "".join("<tr><td class='ltr'>%s</td><td>%s</td><td class='code ltr'>%s</td><td>%s</td><td class='ltr'>%s</td><td>%s</td></tr>"
                       % (esc(when(e.get("t"))), esc(names.get(e.get("event"), e.get("event"))), esc(e.get("device") or ""),
                          esc(e.get("user") or ""), esc(e.get("ip") or ""), esc(e.get("detail") or ""))
                       for e in self.hub.audit_tail())
        self.html("گزارش پشتیبانی", "<div class='wrap'>%s<div class='card'><h2>گزارش رویدادها</h2><table><tr><th>زمان</th>"
                  "<th>رویداد</th><th>دستگاه</th><th>پشتیبان</th><th>IP</th><th>جزئیات</th></tr>%s</table></div></div>"
                  % (self.topbar(staff), rows))


class Proxy(Base):
    """Forwards a staff browser to one router's panel through its tunnel."""

    def gone(self, text):
        body = page("جلسه پشتیبانی", "<div class='wrap'><div class='card' style='max-width:520px;margin:12vh auto'>"
                    "<h2>%s</h2><a class='btn' href='%s'>بازگشت به پورتال پشتیبانی</a></div></div>"
                    % (esc(text), esc(self.hub.cfg["public_url"])))
        self.send(403, body, headers=[("Set-Cookie", "nphub_p=; Max-Age=0; Path=/; HttpOnly")])

    def handle_any(self):
        split = urllib.parse.urlsplit(self.path)
        if split.path == "/__nphub/enter":
            token = self.hub.enter(urllib.parse.parse_qs(split.query).get("t", [""])[0])
            if not token:
                return self.gone("لینک ورود منقضی شده یا قبلاً استفاده شده است.")
            v, _ = self.hub.viewer(token)
            self.hub.audit("viewer-enter", v["device"], v["user"], self.client_ip())
            flags = "; Secure" if self.secure("proxy_url") else ""
            return self.redirect(PANEL_PATH, [("Set-Cookie", "nphub_p=%s; Path=/; HttpOnly; SameSite=Lax%s" % (token, flags))])
        token = self.cookies().get("nphub_p", "")
        v, target = self.hub.viewer(token)
        if split.path == "/__nphub/end":
            if v:
                with self.hub.lock:
                    self.hub.viewers.pop(token, None)
                self.hub.audit("viewer-end", v["device"], v["user"], self.client_ip())
            return self.redirect(self.hub.cfg["public_url"], [("Set-Cookie", "nphub_p=; Max-Age=0; Path=/; HttpOnly")])
        if not v:
            return self.gone("جلسه پشتیبانی تمام شده یا مشتری آن را بسته است.")
        self.forward(v, target)

    do_GET = do_POST = do_PUT = do_DELETE = do_HEAD = do_OPTIONS = do_PATCH = handle_any

    def forward(self, v, target):
        try:
            body = self.read_body(64 * 1024 * 1024)
        except ValueError:
            return self.send(413, b"too large\n", "text/plain")
        headers = {}
        for k, val in self.headers.items():
            if k.lower() not in HOP and k.lower() != "cookie":
                headers[k] = val
        cookies = [p.strip() for p in self.headers.get("Cookie", "").split(";")
                   if p.strip() and not p.strip().startswith(("nphub_p=", "sysauth"))]
        if target["sid"]:
            cookies += ["sysauth_http=" + target["sid"], "sysauth_https=" + target["sid"]]
        if cookies:
            headers["Cookie"] = "; ".join(cookies)
        headers["Host"] = "127.0.0.1"
        headers["Connection"] = "close"
        if body or self.command in ("POST", "PUT", "PATCH"):
            headers["Content-Length"] = str(len(body))
        if target["scheme"] == "https":
            ctx = ssl.create_default_context()
            ctx.check_hostname = False
            ctx.verify_mode = ssl.CERT_NONE  # the router's self-signed cert, already inside the SSH tunnel
            conn = http.client.HTTPSConnection("127.0.0.1", target["port"], timeout=60, context=ctx)
        else:
            conn = http.client.HTTPConnection("127.0.0.1", target["port"], timeout=60)
        try:
            conn.request(self.command, self.path, body=body or None, headers=headers)
            resp = conn.getresponse()
        except (OSError, http.client.HTTPException):
            conn.close()
            return self.send(502, page("روتر در دسترس نیست", "<div class='wrap'><div class='card'>اتصال تونل روتر قطع است."
                                       " چند ثانیه بعد صفحه را تازه کن.</div></div>"))
        try:
            self.relay(resp, v, target)
        finally:
            conn.close()

    def relay(self, resp, v, target):
        out = []
        for k, val in resp.getheaders():
            lk = k.lower()
            if lk in HOP or lk == "content-encoding":
                continue
            if lk == "location":
                val = re.sub(r"^https?://(127\.0\.0\.1|localhost|\[::1\])(:\d+)?", "", val) or "/"
            if lk == "set-cookie":
                if val.lstrip().startswith(("sysauth", "nphub_p")):
                    continue
                val = re.sub(r";\s*domain=[^;]*", "", val, flags=re.I)
            out.append((k, val))
        ctype = resp.getheader("Content-Type", "")
        if self.command != "HEAD" and resp.status == 200 and ctype.startswith("text/html"):
            data = resp.read(8 * 1024 * 1024 + 1)
            if len(data) <= 8 * 1024 * 1024:
                data = self.banner(data, v, target)
            self.send_response(resp.status, resp.reason)
            for k, val in out:
                self.send_header(k, val)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(data)
            return
        self.send_response(resp.status, resp.reason)
        for k, val in out:
            self.send_header(k, val)
        length = resp.getheader("Content-Length")
        if length and resp.getheader("Transfer-Encoding") is None:
            self.send_header("Content-Length", length)
        self.send_header("Connection", "close")
        self.end_headers()
        if self.command == "HEAD":
            return
        while True:
            chunk = resp.read(65536)
            if not chunk:
                break
            self.wfile.write(chunk)
        self.close_connection = True

    def banner(self, data, v, target):
        bar = ("<div id='nphub-bar' dir='rtl' style='position:fixed;z-index:2147483647;bottom:14px;left:14px;"
               "display:flex;gap:10px;align-items:center;padding:8px 10px 8px 14px;border-radius:999px;"
               "background:#1e1b4b;color:#fff;font:600 13px Tahoma,sans-serif;box-shadow:0 8px 24px rgba(0,0,0,.25)'>"
               "<span style='width:8px;height:8px;border-radius:9px;background:#4ade80'></span>"
               "<span>پشتیبانی راه دور · <b style='direction:ltr;unicode-bidi:isolate'>%s</b> · تا %s</span>"
               "<a href='/__nphub/end' style='background:#f87171;color:#fff;padding:4px 12px;border-radius:999px;"
               "text-decoration:none'>پایان</a></div>") % (
            esc(v["device"]), esc(time.strftime("%H:%M", time.localtime(target["expires"]))))
        idx = data.lower().rfind(b"</body>")
        payload = bar.encode()
        return data[:idx] + payload + data[idx:] if idx >= 0 else data + payload


# ---------------------------------------------------------------- CLI
def serve(cfg):
    hub = Hub(cfg)
    if not hub.users():
        print("warning: no staff accounts yet; add one with: netpilot-hub.py adduser NAME", file=sys.stderr)
    if not hub.host_key:
        print("warning: cannot read host_key_file %s" % cfg["host_key_file"], file=sys.stderr)
    servers = []
    for key, handler in (("portal_listen", Portal), ("proxy_listen", Proxy)):
        host, port = cfg[key].rsplit(":", 1)
        cls = type(handler.__name__, (handler,), {"hub": hub})
        srv = Server((host.strip("[]"), int(port)), cls)
        if cfg.get("tls_cert"):
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ctx.load_cert_chain(cfg["tls_cert"], cfg["tls_key"])
            srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
        servers.append(srv)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        print("%s on %s" % (handler.__name__.lower(), cfg[key]), file=sys.stderr)
    try:
        while True:
            time.sleep(15)
            hub.sweep()
    except KeyboardInterrupt:
        pass


def main():
    ap = argparse.ArgumentParser(description="NetPilot support hub " + VERSION)
    ap.add_argument("--config", default=os.environ.get("NETPILOT_HUB_CONFIG", DEFAULT_CONFIG))
    sub = ap.add_subparsers(dest="cmd", required=True)
    init = sub.add_parser("init", help="write a new config")
    init.add_argument("--domain", required=True, help="public DNS name of this server")
    init.add_argument("--ssh-port", type=int, default=22)
    init.add_argument("--proxy-port", type=int, default=8443)
    init.add_argument("--data-dir", default=DEFAULTS["data_dir"])
    add = sub.add_parser("adduser")
    add.add_argument("name")
    add.add_argument("--password-stdin", action="store_true")
    sub.add_parser("deluser").add_argument("name")
    sub.add_parser("serve")
    sub.add_parser("token", help="print the enrol token for routers")
    args = ap.parse_args()

    if args.cmd == "init":
        if os.path.exists(args.config):
            raise SystemExit("%s already exists" % args.config)
        if not re.match(r"^[A-Za-z0-9.-]{1,253}$", args.domain):
            raise SystemExit("bad domain")
        os.makedirs(os.path.dirname(args.config) or ".", exist_ok=True)
        cfg = dict(DEFAULTS, public_url="https://" + args.domain,
                   proxy_url="https://%s:%d" % (args.domain, args.proxy_port), ssh_host=args.domain,
                   ssh_port=args.ssh_port, enroll_token=secrets.token_urlsafe(32), data_dir=args.data_dir,
                   authorized_keys=os.path.join(args.data_dir, "authorized_keys"))
        write_json(args.config, cfg, 0o640)
        print(args.config)
        return
    cfg = load_config(args.config)
    users_file = os.path.join(cfg["data_dir"], "users.json")
    if args.cmd == "token":
        print(cfg["enroll_token"])
    elif args.cmd == "adduser":
        if not USER_RE.match(args.name):
            raise SystemExit("user name: 2-32 of a-z 0-9 _ . - starting with a letter")
        pw = sys.stdin.readline().rstrip("\n") if args.password_stdin else getpass.getpass("password: ")
        if len(pw) < 10:
            raise SystemExit("password must be at least 10 characters")
        os.makedirs(cfg["data_dir"], mode=0o700, exist_ok=True)
        users = read_json(users_file, {})
        users[args.name] = password_hash(pw)
        write_json(users_file, users)
        print("saved " + args.name)
    elif args.cmd == "deluser":
        users = read_json(users_file, {})
        users.pop(args.name, None)
        write_json(users_file, users)
    elif args.cmd == "serve":
        serve(cfg)


if __name__ == "__main__":
    main()
