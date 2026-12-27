#!/usr/bin/env python3
"""Tool Rejoin 1.15.0 (Full) - chạy trong Termux, cần root.

Chạy: python rejoin.py   (python rejoin.py --auto: rejoin ngay, không menu, dùng được khi chạy nền bằng root)
"""
import fcntl
import getpass
import http.client
import json
import os
import base64
import collections
import hashlib
import hmac
import queue
import random
import re
import select
import shlex
import shutil
import signal
import sqlite3
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
import traceback
import urllib.error
import urllib.request
import zlib
from urllib.parse import parse_qs, urlparse

# Chạy bằng root (tách khỏi Termux, vd: su -c "python rejoin.py --auto"): dùng thư mục Termux và không gọi su lồng nhau.
ROOT = os.geteuid() == 0
TERMUX_HOME = "/data/data/com.termux/files/home"
TERMUX_BIN = "/data/data/com.termux/files/usr/bin"
if ROOT:
    if os.path.isdir(TERMUX_HOME):
        os.environ["HOME"] = TERMUX_HOME
    if TERMUX_BIN not in os.environ.get("PATH", "").split(":"):
        os.environ["PATH"] = os.environ.get("PATH", "/system/bin") + ":" + TERMUX_BIN
    os.umask(0)          # file mới tạo ai cũng ghi được, để chạy Termux thường sau đó không bị lỗi quyền


def su_argv(cmd):
    """Lệnh chạy với quyền root: đã là root thì chạy thẳng, chưa thì gọi su."""
    return ["sh", "-c", cmd] if ROOT else ["su", "-c", cmd]


def fix_owner():
    """Chạy bằng root thì file ~/.rejoin.* mới tạo thuộc root: trả về cho chủ thư mục Termux."""
    if not ROOT:
        return
    try:
        home = os.path.expanduser("~")
        st = os.stat(home)
        for name in os.listdir(home):
            if name.startswith(".rejoin.") or name == "rejoin.out":
                os.chown(os.path.join(home, name), st.st_uid, st.st_gid)
    except OSError:
        pass


CONFIG = os.path.expanduser("~/.rejoin.json")
PKG_VNG = "com.roblox.client.vnggames"
PKG_GLOBAL = "com.roblox.client"
API_PKG = "com.termux.api"
DEFAULT_PLACE = "4520749081"  # King Legacy
AUTOEXEC = "/storage/emulated/0/Delta/Autoexecute"
COOKIE_FILE = os.path.expanduser("~/.rejoin.cookie")
STOP = os.path.expanduser("~/.rejoin.stop")
LOCK = os.path.expanduser("~/.rejoin.lock")
CHECK_EVERY = 15    # giây giữa 2 lần kiểm tra
REJOIN_DELAY = (15, 20)  # giây chờ sau khi bị out rồi mới vào lại
TERMUX_GRACE = 60   # ở Termux quá lâu thì tính là đã thoát game
LOAD_WAIT = 60      # giây chờ game tải sau khi mở
MIN_RESET_MIN = 10  # reset theo thời gian: tối thiểu 10 phút một lần, ngắn hơn là vô ích
RAM_RESET_COOLDOWN = 300  # reset vì RAM thấp: phải cách lần mở Roblox ít nhất 300 giây, tránh reset liên tục

# Mã lỗi Roblox: 266/277 mất kết nối, 267 bị kick, 268 lỗi bất thường,
# 278 treo máy 20 phút, 279 không vào được server
DC_PATTERN = re.compile(
    r"(lost connection|disconnect\w*|error ?code).{0,60}?\b(266|267|268|273|277|278|279)\b",
    re.IGNORECASE,
)

# Dòng log báo đã vào được server (có thể khác theo phiên bản Roblox)
JOIN_PATTERN = re.compile(
    r"game_join_loadtime|connection accepted|onGameLoaded|replicator created", re.IGNORECASE)

disconnected = threading.Event()
joined = threading.Event()
tries = 0
launched_at = 0.0   # lúc mở Roblox gần nhất (để tính giờ reset giảm RAM)
last_note = None
note_queue = queue.Queue()
note_done = threading.Event()
use_termux_api = True
running = False                     # đang chạy vòng rejoin
start_request = threading.Event()   # bạn gõ !batdau trong Discord
menu_wait = threading.Event()       # menu đang chờ chọn số (lúc đó !batdau mới có tác dụng)


class Stop(Exception):
    pass


def notify(status, ongoing=True):
    """Ghi trạng thái và đưa vào hàng chờ thông báo (không làm chậm tool)."""
    global last_note
    note = (status, tries, ongoing)
    if note == last_note:
        return
    last_note = note
    log(f"{status} | Số lần thử: {tries}")
    note_queue.put(note)


def send_note(status, count, ongoing):
    global use_termux_api
    text = f"{status}\nSố lần thử: {count}"
    if use_termux_api:
        cmd = ["termux-notification", "--id", "rejoin", "--title", "Auto Rejoin Roblox",
               "--content", text, "--alert-once"]
        if ongoing:
            cmd += ["--ongoing", "--priority", "high", "--button1", "DỪNG",
                    "--button1-action", f"{shutil.which('touch')} '{STOP}'"]
        try:
            if run_quiet(cmd, timeout=15).returncode == 0:
                return
        except (OSError, subprocess.TimeoutExpired):
            pass
        use_termux_api = False
        log("Termux:API không chạy -> dùng thông báo root (không có nút).")
        log("Dừng bằng cách gõ q rồi Enter.")
    post = f"cmd notification post -t 'Auto Rejoin Roblox' rejoin {shlex.quote(text)}"
    run_quiet(["sh", "-c", post] if ROOT else ["su", "-lp", "2000", "-c", post], capture_output=True)


def note_worker():
    while True:
        item = note_queue.get()
        while not note_queue.empty():
            item = note_queue.get()
        send_note(*item)
        if not item[2]:
            note_done.set()


def setup_termux_api():
    """Dùng root cấp quyền cho Termux:API để thông báo không bị treo."""
    global use_termux_api
    if not shutil.which("termux-notification") or not su(f"pm path {API_PKG}"):
        use_termux_api = False
        print("Chưa có nút DỪNG: cần app Termux:API và 'pkg install termux-api'.")
        return
    su(f"pm grant {API_PKG} android.permission.POST_NOTIFICATIONS")
    su(f"dumpsys deviceidle whitelist +{API_PKG}")
    su(f"cmd appops set {API_PKG} RUN_IN_BACKGROUND allow")
    su(f"cmd appops set {API_PKG} RUN_ANY_IN_BACKGROUND allow")






def sleep(seconds):
    """Chờ, nhưng dừng ngay khi bấm nút DỪNG."""
    end = time.time() + seconds
    while True:
        if os.path.exists(STOP):
            raise Stop
        left = end - time.time()
        if left <= 0:
            return
        time.sleep(min(1, left))


roblox_pids = set()


def run_quiet(cmd, **kw):
    if ROOT and isinstance(cmd, list) and cmd[:2] == ["su", "-c"]:
        cmd = su_argv(cmd[2])
    kw.setdefault("stdin", subprocess.DEVNULL)
    kw.setdefault("capture_output", True)
    return subprocess.run(cmd, **kw)


def su(cmd):
    r = run_quiet(["su", "-c", cmd], capture_output=True, text=True, errors="ignore")
    return r.stdout.strip()


VERSION = "1.15.0"
RUN_LOG = os.path.expanduser("~/.rejoin.run.log")   # log lần chạy hiện tại
ALIVE = os.path.expanduser("~/.rejoin.alive")       # có file này lúc mở tool = lần trước tắt đột ngột
recent_log = collections.deque(maxlen=30)
interrupted_state = ""   # trạng thái rejoin nếu tool bị tắt giữa lúc đang chạy


def log(msg):
    line = f"[{time.strftime('%H:%M:%S')}] {msg}"
    print(line, flush=True)
    recent_log.append(line)
    try:
        with open(RUN_LOG, "a", encoding="utf-8") as f:
            f.write(line + "\n")
    except OSError:
        pass


def get_pids(pkg):
    return set(su(f"pidof {pkg}").split())


def build_link(text):
    """Nhận Place ID, link game, hoặc link server riêng."""
    text = text.strip() or DEFAULT_PLACE
    if text.isdigit():
        return f"roblox://experiences/start?placeId={text}"
    url = urlparse(text)
    place = re.search(r"/games/(\d+)", url.path)
    code = parse_qs(url.query).get("privateServerLinkCode")
    if place:
        link = f"roblox://experiences/start?placeId={place.group(1)}"
        return f"{link}&linkCode={code[0]}" if code else link
    return text  # link dạng roblox.com/share?... giữ nguyên




def watch_logcat():
    """Đọc logcat để phát hiện bị kick / mất kết nối khi app vẫn đang mở."""
    proc = subprocess.Popen(
        su_argv("logcat -v brief -T 1"), stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE, text=True, errors="ignore",
    )
    for line in proc.stdout:
        m = re.search(r"\(\s*(\d+)\)", line)
        if not m or m.group(1) not in roblox_pids:
            continue
        if DC_PATTERN.search(line):
            log("Log: " + line.strip()[:150])
            joined.clear()
            disconnected.set()
        elif JOIN_PATTERN.search(line):
            joined.set()


def has_dialog(data):
    """Tìm bảng xám "Disconnected" có nút trắng ở giữa ảnh chụp màn hình."""
    if len(data) < 16:
        return False
    w, h = struct.unpack("<II", data[:8])
    head = len(data) - w * h * 4
    if head not in (12, 16):
        return False
    step = max(4, min(w, h) // 120)

    def px(x, y):
        i = head + (y * w + x) * 4
        return data[i], data[i + 1], data[i + 2]

    xs, ys, total = [], [], 0
    for y in range(h // 8, h * 7 // 8, step):
        for x in range(0, w, step):
            total += 1
            r, g, b = px(x, y)
            if abs(r - 57) <= 6 and abs(g - 59) <= 6 and abs(b - 61) <= 6:
                xs.append(x)
                ys.append(y)
    if len(xs) < total * 0.08:
        return False
    xs.sort()
    ys.sort()
    mx, my = xs[len(xs) // 2], ys[len(ys) // 2]
    if abs(mx - w / 2) > w * 0.12 or abs(my - h / 2) > h * 0.15:
        return False
    # Nút trắng (Reconnect / Leave) nằm ở góc dưới bên phải của bảng
    right, bottom = xs[len(xs) * 98 // 100], ys[len(ys) * 98 // 100]
    area = [px(x, y) for y in range(my, bottom, step) for x in range(mx, right, step)]
    white = sum(1 for p in area if min(p) >= 235)
    return bool(area) and white >= len(area) * 0.1


def foreground():
    """Package của app đang hiển thị trên màn hình ('' nếu không đọc được)."""
    out = su("dumpsys activity activities | grep ResumedActivity; "
             "dumpsys window | grep mCurrentFocus")
    m = re.search(r" ([A-Za-z][\w.]+)/", out)
    return m.group(1) if m else ""


shot_error = ""


def snap(png, timeout):
    """Chụp màn hình bằng root, trả về (dữ liệu, lỗi nếu có).

    Không đọc ảnh qua stdout của su vì su trên một số máy làm hỏng byte >= 0x80
    (0x89 của PNG thành 0xC2 0x89). su chỉ chụp rồi chép file vào thư mục tạm của Termux
    (không cần quyền bộ nhớ), Python tự đọc file đó. Nếu chép không được thì đọc thẳng
    từ /sdcard. su xóa file cũ trước khi chụp để không bao giờ đọc nhầm ảnh cũ."""
    src = f"/sdcard/Download/.rejoin_tmp.{'png' if png else 'raw'}"
    tmp = tempfile.mkdtemp()
    dst = f"{tmp}/shot"
    cmd = ("unset LD_LIBRARY_PATH LD_PRELOAD; "
           f"rm -f {src}; "
           f"OUT=$(/system/bin/screencap {'-p ' if png else ''}{src} 2>&1); CODE=$?; "
           f"cp {src} {dst} 2>/dev/null && chmod 666 {dst} && rm -f {src}; "
           'echo "CODE=$CODE OUT=$OUT"')
    try:
        try:
            r = run_quiet(["su", "-c", cmd], timeout=timeout, text=True, errors="ignore")
        except subprocess.TimeoutExpired:
            return b"", f"quá {timeout} giây (screencap có thể bị treo trên máy này)"
        info = r.stdout.strip()[:150]
        try:
            with open(dst, "rb") as f:
                data = f.read()
        except OSError:
            if not info.startswith("CODE=0"):
                return b"", f"screencap lỗi | {info}"
            try:
                with open(src, "rb") as f:
                    data = f.read()
            except PermissionError:
                return b"", "Termux chưa có quyền bộ nhớ, chạy lệnh: termux-setup-storage"
            except OSError as e:
                return b"", f"không đọc được file ({e.strerror or e}) | {info}"
            finally:
                su(f"rm -f {src}")
        if not data:
            return b"", f"file ảnh rỗng | {info}"
        return data, None
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def screenshot():
    global shot_error
    data, err = snap(False, 15)
    shot_error = err or ""
    return data


termux_since = None


def check_screen(pkg):
    front = foreground()
    global termux_since
    if front == "com.termux":
        termux_since = termux_since or time.time()
        left = int(TERMUX_GRACE - (time.time() - termux_since))
        if left > 0:
            return "skip", f"Đang ở Termux: còn {left}s sẽ tính là thoát game"
        return "exited", "Roblox đang chạy nền, không còn trên màn hình"
    termux_since = None
    if front and front != pkg:
        return "exited", f"Đã thoát khỏi Roblox ({front})"
    shot = screenshot()
    if len(shot) < 16:
        return "skip", f"Không chụp được màn hình: {shot_error}"
    if has_dialog(shot):
        return "dialog", "Thấy bảng Disconnected"
    return "ok", "Đã xem game: không thấy bảng lỗi"


def test_screen():
    print("Chuyển sang màn hình Roblox đang lỗi trong 10 giây...")
    time.sleep(10)
    front, shot = foreground(), screenshot()
    print("App đang hiển thị:", front or "không đọc được")
    print("Dữ liệu ảnh:", len(shot), "byte, đầu ảnh:",
          struct.unpack("<II", shot[:8]) if len(shot) >= 8 else "không có")
    if len(shot) < 16:
        print("Lỗi chụp màn hình:", shot_error)
    print("Nhận ra bảng lỗi:", "CÓ" if has_dialog(shot) else "KHÔNG")
    su("screencap -p /sdcard/Download/rejoin_test.png")
    print("Đã lưu ảnh: Download/rejoin_test.png")


class Account:
    """Hỏi Roblox xem tài khoản còn trong game không (dùng cookie của chính bạn)."""

    def __init__(self, cookie):
        self.cookie, self.csrf = cookie, ""
        me = self.call("https://users.roblox.com/v1/users/authenticated")
        self.id, self.name = me["id"], me["name"]
        self.reset()

    def call(self, url, body=None, retry=True):
        req = urllib.request.Request(url, data=json.dumps(body).encode() if body else None)
        req.add_header("Cookie", f".ROBLOSECURITY={self.cookie}")
        req.add_header("Content-Type", "application/json")
        req.add_header("User-Agent", "Mozilla/5.0")
        if self.csrf:
            req.add_header("X-CSRF-TOKEN", self.csrf)
        try:
            with urllib.request.urlopen(req, timeout=10) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            token = e.headers.get("x-csrf-token")
            if e.code == 403 and token and retry:
                self.csrf = token
                return self.call(url, body, False)
            raise

    def reset(self):
        self.server = None          # (placeId, gameId) của máy này
        self.joined_at = time.time()

    def check(self):
        """Trả về (lý do cần rejoin hoặc None, mô tả)."""
        try:
            p = self.call("https://presence.roblox.com/v1/presence/users",
                          {"userIds": [self.id]})["userPresences"][0]
        except urllib.error.HTTPError as e:
            if e.code == 401:
                return None, "Cookie hết hạn: nhập lại ở mục 4"
            return None, f"Roblox API lỗi {e.code}"
        except (OSError, ValueError, KeyError, IndexError):
            return None, "Không hỏi được Roblox API"

        if p.get("userPresenceType") != 2:
            # Vừa vào game thì Roblox cần một lúc mới cập nhật
            if self.server is None and time.time() - self.joined_at < 90:
                kind = {0: "Offline", 1: "Online"}.get(p.get("userPresenceType"), "khác")
                return None, f"API: acc đang {kind}, chờ vào game"
            return "Tài khoản không còn trong game", "API: không trong game"

        now = (p.get("placeId"), p.get("gameId"))
        if not now[1]:
            return None, "API: đang trong game"
        if self.server is None or now[0] != self.server[0]:
            self.server = now       # lần đầu, hoặc dịch chuyển sang Sea khác
        elif now[1] != self.server[1]:
            return "Tài khoản đang ở server khác (máy khác đăng nhập?)", "API: đổi server"
        return None, "API: đang trong game"

    def online_label(self):
        """Chỉ để hiển thị cho người xem, không đụng vào self.server của vòng rejoin chính."""
        try:
            p = self.call("https://presence.roblox.com/v1/presence/users",
                          {"userIds": [self.id]})["userPresences"][0]
        except (OSError, ValueError, KeyError, IndexError):
            return "❔ Không hỏi được"
        kind = p.get("userPresenceType")
        return "🔴 Offline" if kind == 0 else "🟡 Online (chưa vào game)" if kind == 1 else "🟢 Online (trong game)"


def write_cookie(path, cookie):
    """Ghi .ROBLOSECURITY vào file cookie của WebView (SQLite)."""
    db = sqlite3.connect(path)
    cols = db.execute("PRAGMA table_info(cookies)").fetchall()
    if not cols:
        db.close()
        raise ValueError("file cookie không đúng định dạng")
    now = int((time.time() + 11644473600) * 1_000_000)
    row = {}
    for _, name, ctype, notnull, default, _pk in cols:
        if notnull and default is None:
            kind = ctype.upper()
            row[name] = b"" if "BLOB" in kind else "" if "TEXT" in kind else 0
    values = {
        "host_key": ".roblox.com", "name": ".ROBLOSECURITY", "value": cookie,
        "path": "/", "creation_utc": now, "last_access_utc": now,
        "last_update_utc": now, "expires_utc": now + 365 * 86400 * 1_000_000,
        "is_secure": 1, "is_httponly": 1, "has_expires": 1, "is_persistent": 1,
        "priority": 1, "samesite": -1, "source_scheme": 2, "source_port": 443,
    }
    names = {c[1] for c in cols}
    row.update({k: v for k, v in values.items() if k in names})
    with db:
        db.execute("DELETE FROM cookies WHERE name = '.ROBLOSECURITY'")
        db.execute(f"INSERT INTO cookies ({','.join(row)}) VALUES ({','.join('?' * len(row))})",
                   list(row.values()))
    db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    db.close()


def find_cookie_file(pkg):
    """Dò mọi file tên Cookies trong dữ liệu app, vì mỗi bản Roblox có thể lưu khác nhau.
    Không dựa vào lệnh sqlite3 trên máy (máy Android thường không có sẵn): tải từng file
    về rồi tự kiểm tra bằng sqlite3 của Python."""
    base = f"/data/data/{pkg}"
    found = su(f"find {base} -xdev -iname Cookies -type f 2>/dev/null").splitlines()
    tmp = tempfile.mkdtemp()
    try:
        for i, path in enumerate(found):
            local = f"{tmp}/c{i}"
            # chép bằng cp, không đọc qua stdout của su (có thể làm hỏng dữ liệu nhị phân)
            su(f"cp {shlex.quote(path)} {local} && chmod 666 {local}")
            if not os.path.exists(local) or os.path.getsize(local) < 16:
                continue
            try:
                tables = sqlite3.connect(local).execute(
                    "select 1 from sqlite_master where name='cookies'").fetchone()
            except sqlite3.Error:
                continue
            if tables:
                return path
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    return None


def login_app(pkg, cookie):
    path = find_cookie_file(pkg)
    if not path:
        print("Chưa thấy nơi lưu đăng nhập trong app này.")
        print(f"Mở {'Roblox VNG' if pkg == PKG_VNG else 'Roblox'} một lần rồi nhập lại cookie ở mục 4.")
        if pkg == PKG_VNG:
            print("Roblox VNG dùng hệ thống đăng nhập riêng của VNG, có thể không đăng nhập được bằng cookie này.")
        return
    su(f"am force-stop {pkg}")
    tmp = tempfile.mkdtemp()
    try:
        su(f"[ -f {path}.bak ] || cp -p {path} {path}.bak")
        su(f"for f in {path} {path}-journal {path}-wal; do "
           f"[ -f $f ] && cp $f {tmp}/ && chmod 666 {tmp}/${{f##*/}}; done")
        write_cookie(f"{tmp}/Cookies", cookie)
        done = su(f"cp {tmp}/Cookies {path} && rm -f {path}-journal {path}-wal {path}-shm && echo ok")
        print("Đã ghi cookie vào app Roblox." if done == "ok" else "Ghi cookie thất bại.")
    except (OSError, ValueError, sqlite3.Error) as e:
        print("Không đăng nhập được bằng cookie:", e)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)






def join(cfg):
    global roblox_pids, termux_since, launched_at
    termux_since = None
    notify("⏳ Đang mở Roblox...")
    su(f"am force-stop {cfg['pkg']}")
    sleep(3)
    roblox_pids = set()
    disconnected.clear()
    joined.clear()
    r = run_quiet(
        ["su", "-c", f"am start -a android.intent.action.VIEW -d '{cfg['link']}' {cfg['pkg']}"],
        capture_output=True, text=True, errors="ignore")
    if "Error" in r.stdout + r.stderr:
        log("Lỗi mở game: " + (r.stderr or r.stdout).strip()[:200])
    launched_at = time.time()
    start = time.time()
    while time.time() - start < LOAD_WAIT:
        sleep(3)
        roblox_pids = get_pids(cfg["pkg"])
        if joined.is_set() or disconnected.is_set():
            return
        notify("🔄 Đang vào game...")


def reset_conf(cfg):
    """(số phút, số MB) đã đặt cho việc reset Roblox giảm RAM; 0 = không đặt. Giá trị lạ coi như không đặt."""
    out = []
    for key in ("reset_min", "reset_ram"):
        v = cfg.get(key, 0)
        out.append(v if isinstance(v, int) and not isinstance(v, bool) and v > 0 else 0)
    return out[0], out[1]


def reset_enabled(cfg):
    """Công tắc bật/tắt. Chưa từng bấm công tắc (cài đặt từ bản 1.13) thì coi là bật nếu đã đặt giá trị."""
    v = cfg.get("reset_on")
    return v if isinstance(v, bool) else any(reset_conf(cfg))


def reset_text(cfg):
    if not reset_enabled(cfg):
        return "Tắt"
    minutes, ram = reset_conf(cfg)
    parts = ([f"mỗi {minutes} phút"] if minutes else []) + ([f"RAM trống < {ram} MB"] if ram else [])
    return "Bật: " + " | ".join(parts) if parts else "Bật (chưa đặt giá trị)"


def maintenance_reason(cfg):
    """Đến lúc reset Roblox để giảm RAM (theo thời gian, hoặc RAM trống quá thấp)? Trả về lý do hoặc None.
    Công tắc tắt thì không bao giờ reset."""
    if not reset_enabled(cfg):
        return None
    minutes, ram = reset_conf(cfg)
    age = time.time() - launched_at
    if minutes and age >= minutes * 60:
        return f"Roblox đã chạy {minutes} phút, reset để giảm RAM"
    if ram and age >= RAM_RESET_COOLDOWN:
        free = mem_available_mb()
        if free is not None and free < ram:
            return f"RAM trống chỉ còn {free} MB (dưới {ram} MB), reset Roblox để giảm RAM"
    return None


def ask_int(prompt, lo, hi, current):
    """Hỏi một số trong [lo, hi] hoặc 0 (bỏ). Enter = giữ giá trị hiện tại. Trả về None nếu hủy."""
    while True:
        try:
            raw = input(prompt).strip()
        except (KeyboardInterrupt, EOFError):
            print()
            return None
        if not raw:
            return current
        if raw.isdigit() and (int(raw) == 0 or lo <= int(raw) <= hi):
            return int(raw)
        print(f"Nhập 0 (bỏ) hoặc số từ {lo} đến {hi}.")


def ask_reset_minutes(current):
    return ask_int(f"Reset mỗi bao nhiêu phút? ({MIN_RESET_MIN}-1440, 0 = không dùng, Enter = giữ {current}): ",
                   MIN_RESET_MIN, 1440, current)


def ask_reset_ram(current, free):
    ram = ask_int(f"Reset khi RAM trống dưới bao nhiêu MB? (200-4000, 0 = không dùng, Enter = giữ {current}): ",
                  200, 4000, current)
    if ram and free is not None and ram >= free:
        print(f"{Y}Ngưỡng {ram} MB cao hơn RAM trống bây giờ ({free} MB): nếu RAM vẫn thấp như vậy,")
        print(f"tool sẽ reset Roblox cứ mỗi {RAM_RESET_COOLDOWN // 60} phút.{X}")
        if input("Vẫn dùng ngưỡng này? (y/N): ").strip().lower() not in ("y", "yes", "có", "co"):
            return None
    return ram


def setup_reset():
    """Mục 13: bật/tắt và đặt giá trị cho việc reset Roblox giảm RAM (tool đóng Roblox rồi vào lại)."""
    try:
        while True:
            s = load_settings()
            minutes, ram = reset_conf(s)
            on = reset_enabled(s)
            free = mem_available_mb()
            print(CLEAR, end="")
            print(f"{C}{B}🧹 Reset Roblox giảm RAM{X}   Trạng thái: "
                  + (f"{G}{B}BẬT{X}" if on else f"{Y}{B}TẮT{X}"))
            print("Tool đóng Roblox rồi vào lại (không tính là lỗi, không tăng số lần thử).\n")
            print(f"  {C}1){X} {Y}{'Tắt' if on else 'Bật'}{X}")
            print(f"  {C}2){X} {Y}Theo thời gian:{X} {f'mỗi {minutes} phút' if minutes else 'không dùng'}")
            print(f"  {C}3){X} {Y}Khi RAM thấp:{X} {f'trống dưới {ram} MB' if ram else 'không dùng'}")
            if free is not None:
                print(f"\nRAM trống bây giờ: {free} MB (lúc đang mở Roblox số này thấp hơn)")
            choice = input("\nChọn [1-3], Enter = về menu: ").strip()
            if not choice:
                return
            if choice == "1":
                if on:
                    save_settings(reset_on=False)
                    print("Đã tắt.")
                else:
                    if not (minutes or ram):
                        print("Chưa đặt gì. Đặt thời gian và/hoặc ngưỡng RAM trước (Enter = bỏ qua):")
                        minutes = ask_reset_minutes(0)
                        if minutes is None:
                            continue
                        ram = ask_reset_ram(0, free)
                        if ram is None:
                            ram = 0
                    if not (minutes or ram):
                        print("Không đặt gì nên chưa bật được.")
                    else:
                        save_settings(reset_on=True, reset_min=minutes, reset_ram=ram)
                        print("Đã bật: " + reset_text(load_settings()))
            elif choice == "2":
                value = ask_reset_minutes(minutes)
                if value is not None:
                    save_settings(reset_min=value)
                    print("Đã lưu." + ("" if on else " (Đang TẮT: bật ở mục 1 thì mới chạy.)"))
            elif choice == "3":
                value = ask_reset_ram(ram, free)
                if value is not None:
                    save_settings(reset_ram=value)
                    print("Đã lưu." + ("" if on else " (Đang TẮT: bật ở mục 1 thì mới chạy.)"))
            else:
                print("Chọn 1, 2 hoặc 3.")
            time.sleep(1.5)
    except (KeyboardInterrupt, EOFError):
        print("\nĐã hủy.")


def run(cfg):
    global roblox_pids, tries
    su("logcat -c")
    threading.Thread(target=watch_logcat, daemon=True).start()
    join(cfg)
    if cfg.get("account"):
        cfg["account"].reset()
    came_back = False
    while True:
        roblox_pids = get_pids(cfg["pkg"])
        reason, maintenance = None, False
        if force_rejoin.is_set():
            reason = "Lệnh !rejoin từ Discord"
        elif not roblox_pids:
            reason = "Roblox đã thoát / bị văng"
        elif disconnected.is_set():
            reason = "Bị kick hoặc mất kết nối"
        elif (due := maintenance_reason(cfg)):
            reason, maintenance = due, True      # reset chủ động để giảm RAM, không phải lỗi
        else:
            # Hướng 1: game còn trên màn hình không, có bảng lỗi không
            state, detail = check_screen(cfg["pkg"])
            log(detail)
            if state in ("dialog", "exited"):
                sleep(5)  # xem lại lần nữa cho chắc
                if check_screen(cfg["pkg"])[0] == state:
                    reason = detail
            # Hướng 2: cookie, acc còn online trong game không
            account = cfg.get("account")
            if account and not reason:
                problem, detail = account.check()
                log(detail)
                if detail == "API: đang trong game":
                    joined.set()
                elif problem or "chờ vào game" in detail:
                    joined.clear()
                if problem:
                    sleep(10)  # hỏi lại lần nữa cho chắc
                    reason = account.check()[0]

        if reason:
            manual = force_rejoin.is_set()
            force_rejoin.clear()
            icon = "🧹" if maintenance else "⚠️"
            tell(f"{icon} {reason}")
            su(f"am force-stop {cfg['pkg']}")  # thoát hẳn game ngay
            log("Đã tắt Roblox.")
            left = 0 if manual else (3 if maintenance else random.randint(*REJOIN_DELAY))
            while left > 0:
                notify(f"{icon} {reason}. Vào lại sau {left}s")
                step = min(5, left)
                sleep(step)
                left -= step
            while run_quiet(["su", "-c", "ping -c 1 -W 3 8.8.8.8"],
                                 capture_output=True).returncode != 0:
                notify("📵 Chưa có mạng, đang chờ...")
                sleep(10)
            if not maintenance:
                tries += 1
            join(cfg)
            force_rejoin.clear()
            came_back = True
            if cfg.get("account"):
                cfg["account"].reset()
            continue

        if joined.is_set():
            notify("✅ Đã vào game")
            if came_back:
                came_back = False
                tell("✅ Đã vào lại game")
        else:
            notify("❔ Roblox đang mở (chưa xác nhận đã vào game)")
        until = time.time() + CHECK_EVERY
        while time.time() < until and not force_rejoin.is_set():
            sleep(1)


C, M, G, Y, B, X = "\033[96m", "\033[95m", "\033[92m", "\033[93m", "\033[1m", "\033[0m"
CLEAR = "\033[3J\033[2J\033[H"  # xóa màn hình và cả phần cuộn phía trên
BANNER = r"""
████████╗ ██████╗  ██████╗ ██╗
╚══██╔══╝██╔═══██╗██╔═══██╗██║
   ██║   ██║   ██║██║   ██║██║
   ██║   ██║   ██║██║   ██║██║
   ██║   ╚██████╔╝╚██████╔╝███████╗
   ╚═╝    ╚═════╝  ╚═════╝ ╚══════╝
██████╗ ███████╗     ██╗ ██████╗ ██╗███╗   ██╗
██╔══██╗██╔════╝     ██║██╔═══██╗██║████╗  ██║
██████╔╝█████╗       ██║██║   ██║██║██╔██╗ ██║
██╔══██╗██╔══╝  ██   ██║██║   ██║██║██║╚██╗██║
██║  ██║███████╗╚█████╔╝╚██████╔╝██║██║ ╚████║
╚═╝  ╚═╝╚══════╝ ╚════╝  ╚═════╝ ╚═╝╚═╝  ╚═══╝"""


def load_settings():
    settings = {"pkg": PKG_VNG, "link": build_link("")}
    try:
        with open(CONFIG) as f:
            settings.update(json.load(f))
    except (OSError, ValueError):
        pass
    return settings


def save_settings(**changes):
    settings = load_settings()
    settings.update(changes)
    with open(CONFIG, "w") as f:
        json.dump(settings, f)


def show_menu():
    s = load_settings()
    wide = shutil.get_terminal_size().columns >= 47
    line = G + "═" * min(44, shutil.get_terminal_size().columns) + X
    place = "King Legacy" if s["link"] == build_link("") else "Tùy chọn"
    print(CLEAR, end="")
    print(C + B + (BANNER if wide else "\n★ TOOL REJOIN ★") + X)
    print(f"\n{M}{B}Version : {VERSION}{X}\n{line}")
    items = [("1", "🚀", "Start Rejoin"), ("2", "🎮", "Chọn VNG / Quốc tế"),
             ("3", "📍", "Chọn Place"), ("4", "🍪", "Nhập Cookie"),
             ("5", "📜", "Nhập Script"), ("6", "❌", "Exit")]
    items += [("7", "🤖", "Bot Discord"), ("8", "📷", "Chụp Test / Phút báo cáo"),
              ("9", "📦", "Cài APK trong Download"), ("10", "📨", "Gửi tin lên Discord"),
              ("11", "🔑", "Mã cài đặt (lưu / dán)"), ("12", "🪝", "Webhook gửi log"),
              ("13", "🧹", "Reset Roblox giảm RAM")]
    for number, icon, text in items:
        print(f"  {C}{number}){X} {icon} {Y}{text}{X}")
    print(f"  {C}u){X} 🔄 {Y}Thoát để cập nhật{X}")
    print(line)
    print(f" Bản    : {G}{'VNG' if s['pkg'] == PKG_VNG else 'Quốc tế'}{X}")
    print(f" Place  : {G}{place}{X}")
    print(f" Cookie : {G}{'Đã lưu' if os.path.exists(COOKIE_FILE) else 'Chưa có'}{X}")
    conf = load_discord()
    every = f"Đã cài, báo cáo {'mỗi %d phút' % conf.get('minutes', 10) if conf.get('minutes', 10) else 'tắt'}" if conf else "Chưa cài"
    print(f" Discord: {G}{every}{X}")
    print(f" Webhook: {G}{'Đã cài' if load_webhook() else 'Chưa cài'}{X}")
    print(f" Reset  : {G}{reset_text(s)}{X}")
    if conf:
        print(f" Gõ {G}!batdau{X} trong Discord để chạy từ xa")
    print(line)


def choose_pkg():
    print("[1] VNG\n[2] Quốc tế")
    choice = input("Chọn (Enter = VNG): ").strip()
    if choice not in ("", "1", "2"):
        print("Chỉ nhập 1 hoặc 2.")
        return
    save_settings(pkg=PKG_GLOBAL if choice == "2" else PKG_VNG)
    print("Đã lưu.")


def choose_place():
    link = build_link(input("Place ID / link (Enter = King Legacy): "))
    if "'" in link:
        print("Link không hợp lệ.")
        return
    save_settings(link=link)
    print("Đã lưu.")


def set_cookie():
    print("Chọn đúng bản Roblox (mục 2) trước khi nhập.")
    print("KHÔNG gửi cookie cho ai. Chữ dán vào sẽ không hiện.")
    cookie = getpass.getpass("Cookie (Enter = hủy): ").strip().strip('"')
    cookie = cookie.replace(".ROBLOSECURITY=", "")
    if not cookie:
        return
    try:
        account = Account(cookie)
    except (OSError, ValueError, KeyError):
        print("Cookie sai, hết hạn hoặc mất mạng.")
        return
    with os.fdopen(os.open(COOKIE_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
        f.write(cookie)
    print(f"Tài khoản: {account.name}")
    choice = input("Đăng nhập cookie này vào app Roblox? (y/N): ").strip().lower()
    if choice in ("y", "yes", "có", "co"):
        login_app(load_settings()["pkg"], cookie)
    else:
        print("Bỏ qua, chỉ dùng cookie để theo dõi trạng thái.")


def saved_account():
    try:
        with open(COOKIE_FILE) as f:
            return Account(f.read().strip())
    except FileNotFoundError:
        return None
    except (OSError, ValueError, KeyError):
        print("Không dùng được cookie (hết hạn hoặc mất mạng).")
        return None


def read_paste(prompt):
    """Đọc script dán vào, Enter là xong. Nhận cả dán nhiều dòng và dòng rất dài."""
    if not sys.stdin.isatty():
        return input(prompt)
    print(prompt, end="", flush=True)
    fd = sys.stdin.fileno()
    old, new = termios.tcgetattr(fd), termios.tcgetattr(fd)
    new[3] &= ~termios.ICANON       # bỏ giới hạn 4096 ký tự mỗi dòng
    new[6][termios.VMIN], new[6][termios.VTIME] = 1, 0
    data = b""
    try:
        termios.tcsetattr(fd, termios.TCSANOW, new)
        while True:
            data += os.read(fd, 65536)
            if data.endswith(b"\n") and not select.select([fd], [], [], 0.7)[0]:
                break
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, old)
    text, changed = data.decode("utf-8", errors="replace"), 1
    while changed:                  # xử lý phím xóa
        text, changed = re.subn("[^\x7f\n]\x7f", "", text)
    return text.replace("\x7f", "").rstrip("\n")


def save_script():
    name = input("1. Tên file: ").strip()
    name = re.sub(r"\.txt$", "", name, flags=re.IGNORECASE)
    name = re.sub(r"[^\w\- ]", "", name).strip() or "script"
    script = read_paste("2. Script: ")
    if not script.strip():
        print("Chưa nhập script, không lưu.")
        return
    path = f"{AUTOEXEC}/{name}.txt"
    content = (script + "\n").encode("utf-8")
    with tempfile.NamedTemporaryFile(delete=False) as f:
        f.write(content)
    try:
        # chép qua file tạm vì su trên một số máy không nhận dữ liệu truyền thẳng
        size = su(f"mkdir -p {AUTOEXEC} && cat {shlex.quote(f.name)} > {shlex.quote(path)} "
                  f"&& wc -c < {shlex.quote(path)}")
    finally:
        os.remove(f.name)
    if size.strip() == str(len(content)):
        print(f"Đã lưu: {path} ({size.strip()} byte)")
    else:
        print("Lưu thất bại, file chưa đủ nội dung.")


DISCORD_FILE = os.path.expanduser("~/.rejoin.discord")
force_rejoin = threading.Event()
shot_lock = threading.Lock()
bot = None
HELP = "Lệnh: `!batdau`  `!status`  `!anh`  `!rejoin`  `!stop`"


PNG_SIG, PNG_END = b"\x89PNG\r\n\x1a\n", b"IEND\xaeB`\x82"


def screenshot_png():
    """Trả về (ảnh PNG, lý do lỗi nếu có). Chi tiết cách chụp xem ở snap()."""
    with shot_lock:
        data, err = snap(True, 25)
    if err:
        return None, err
    if not data.startswith(PNG_SIG) or not data.endswith(PNG_END):
        preview = data[:32].hex()
        return None, f"ảnh không hợp lệ ({len(data)} byte, đầu: {preview})"
    return data, None


def divider(text):
    """Vạch ngăn dài bằng dòng rộng nhất của tin nhắn. Gạch ngang dài rộng khoảng 1 em,
    chữ thường khoảng 0.55 em, emoji khoảng 1.2 em nên đổi từ độ rộng sang số gạch."""
    widest = 0.0
    for line in text.replace("**", "").replace("`", "").splitlines():
        width = sum(0.3 if c == " " else 1.2 if ord(c) > 0x2000 else 0.55
                    for c in line if c not in "\ufe0f\u200d")
        widest = max(widest, width)
    return "—" * max(10, min(round(widest), 34))


def with_dividers(text):
    """Kẹp tin nhắn giữa 2 vạch ngăn để dễ phân biệt các tin với nhau."""
    text = text[:1800]
    line = divider(text)
    return f"{line}\n{text}\n{line}"


def discord_call(conf, path, text=None, png=None, plain=False):
    # đường dẫn "/messages..." là của kênh đã chọn, còn lại (/users/@me/guilds...) gọi thẳng
    url = path if not path.startswith("/messages") else f"/channels/{conf['channel']}{path}"
    req = urllib.request.Request(f"https://discord.com/api/v10{url}")
    req.add_header("Authorization", f"Bot {conf['token']}")
    req.add_header("User-Agent", "DiscordBot (https://localhost, 1.2.0)")
    if text is not None:
        body = json.dumps({"content": text[:2000] if plain else with_dividers(text),
                           "allowed_mentions": {"parse": []}}).encode()
        kind = "application/json"
        if png:
            mark = f"rejoin{random.getrandbits(64):x}"
            body = (f"--{mark}\r\nContent-Disposition: form-data; name=\"payload_json\"\r\n"
                    "Content-Type: application/json\r\n\r\n").encode() + body + (
                    f"\r\n--{mark}\r\nContent-Disposition: form-data; name=\"files[0]\"; "
                    "filename=\"man_hinh.png\"\r\nContent-Type: image/png\r\n\r\n").encode() + (
                    png + f"\r\n--{mark}--\r\n".encode())
            kind = f"multipart/form-data; boundary={mark}"
        req.add_header("Content-Type", kind)
        req.data = body
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        if e.code == 429:           # gửi quá nhanh: chờ rồi thử lại
            time.sleep(min(float(e.headers.get("Retry-After", 5)), 30))
            return discord_call(conf, path, text, png, plain)
        raise


def discord_error(e):
    code = getattr(e, "code", None)
    return {401: "Token sai", 403: "Bot thiếu quyền trong kênh",
            404: "Sai ID kênh"}.get(code, f"Lỗi Discord: {code or e}")


def load_discord():
    try:
        with open(DISCORD_FILE) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def report(cfg, title):
    account = cfg.get("account")
    place = re.search(r"placeId=(\d+)", cfg["link"])
    game = ("King Legacy" if place and place.group(1) == DEFAULT_PLACE
            else f"Place {place.group(1)}" if place else "Link tùy chọn")
    if running:
        state = f"{last_note[0] if last_note else 'Đang khởi động'} (số lần thử: {tries})"
    else:
        state = "⏸️ Chưa chạy rejoin (gõ !batdau để bắt đầu)"
    return "\n".join([
        f"**{title}**",
        f"📅 {time.strftime('%d/%m/%Y')}  🕒 {time.strftime('%H:%M:%S')}",
        f"👤 Acc: {account.name if account else 'Chưa có cookie'}",
        f"🌐 Trạng thái acc: {account.online_label() if account else 'Chưa có cookie'}",
        f"🎮 Game: {game}",
        f"🌏 Bản: {'VNG' if cfg['pkg'] == PKG_VNG else 'Quốc tế'}",
        f"📱 Máy: {cfg.get('device') or 'không rõ'}",
        f"📊 {state}"])


class DiscordBot:
    """Nhận lệnh bằng cách hỏi Discord 3 giây một lần (không cần cài thêm thư viện)."""

    def __init__(self, conf, cfg):
        self.conf, self.cfg = conf, cfg
        self.queue, self.end, self.error = queue.Queue(), threading.Event(), ""
        self.post(report(cfg, "🟢 Máy đã sẵn sàng") + "\n" + HELP)
        self.thread = threading.Thread(target=self.loop, daemon=True)
        self.thread.start()

    def post(self, text, png=None):
        self.queue.put((text, png))

    def flush(self):
        while not self.queue.empty():
            text, png = self.queue.get()
            discord_call(self.conf, "/messages", text, png)

    def picture(self, title):
        png, err = screenshot_png()
        self.post(report(self.cfg, title) + (f"\n⚠️ Không chụp được màn hình: {err}" if err else ""), png)

    def command(self, word):
        if word == "!batdau":
            if running:
                self.post("⚠️ Rejoin đang chạy rồi.")
            elif not menu_wait.is_set():
                self.post("⚠️ Tool đang bận ở màn hình cài đặt, về menu rồi gõ lại !batdau.")
            else:
                start_request.set()
                self.post("🚀 Đã nhận, đang bắt đầu rejoin.")
        elif word == "!status":
            self.post(report(self.cfg, "📋 Tình trạng"))
        elif word == "!anh":
            self.picture("📸 Ảnh màn hình")
        elif word == "!rejoin":
            if not running:
                self.post("⚠️ Chưa chạy rejoin, gõ !batdau trước.")
            else:
                force_rejoin.set()
                self.post("🔄 Đã nhận, sẽ vào lại game.")
        elif word == "!stop":
            if not running:
                self.post("⚠️ Rejoin chưa chạy.")
            else:
                self.post("⏹️ Đã nhận, đang dừng rejoin và thoát Roblox.")
                self.flush()
                open(STOP, "w").close()
        elif word.startswith("!"):
            self.post(HELP)

    def loop(self):
        last, every, next_report, was_running = None, None, 0, False
        while not self.end.is_set():
            try:
                if last is None:
                    newest = discord_call(self.conf, "/messages?limit=1")
                    last = newest[0]["id"] if newest else "0"
                self.flush()
                found = discord_call(self.conf, f"/messages?after={last}&limit=20")
                for m in sorted(found, key=lambda m: int(m["id"])):
                    last = m["id"]
                    if m["author"]["id"] != self.conf["user"]:
                        continue            # chỉ nghe lệnh của bạn
                    if not m["content"]:
                        log("Discord: bật Message Content Intent cho bot.")
                    self.command(m["content"].strip().lower())
                # báo cáo định kỳ chỉ gửi khi đang chạy rejoin; đổi số phút ở mục 8 có hiệu lực ngay
                new_every = self.conf.get("minutes", 10) * 60
                if new_every != every or (running and not was_running):
                    every = new_every
                    next_report = time.time() + every
                was_running = running
                if every and running and time.time() >= next_report:
                    next_report = time.time() + every
                    self.post(report(self.cfg, "⏰ Báo cáo định kỳ"))
                self.error = ""
            except (OSError, ValueError, KeyError, http.client.HTTPException) as e:
                if discord_error(e) != self.error:
                    self.error = discord_error(e)
                    log(self.error)
            self.end.wait(3)

    def close(self, quiet=False):
        self.end.set()
        self.thread.join(10)
        if not quiet:
            self.post(report(self.cfg, "⏹️ Tool đã dừng"))
        try:
            self.flush()
        except (OSError, ValueError, http.client.HTTPException) as e:
            log(discord_error(e))


def tell(title):
    """Gửi cảnh báo tự động, chỉ chữ. Ảnh chỉ gửi khi tự nhập !anh."""
    if bot:
        bot.post(report(bot.cfg, title))


def save_discord(conf):
    with os.fdopen(os.open(DISCORD_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
        json.dump(conf, f)


# ---- Webhook Discord: gửi log khi tool bị văng/thoát (không cần bot) ----
WEBHOOK_FILE = os.path.expanduser("~/.rejoin.webhook")
SAFE_WEBHOOK = re.compile(
    r"https://(?:(?:canary|ptb)\.)?discord(?:app)?\.com/api/webhooks/\d{15,25}/[\w\-]{20,150}")


def load_webhook():
    try:
        with open(WEBHOOK_FILE) as f:
            url = json.load(f).get("url")
    except (OSError, ValueError, AttributeError):
        return None
    return url if isinstance(url, str) and SAFE_WEBHOOK.fullmatch(url) else None


def save_webhook(url):
    with os.fdopen(os.open(WEBHOOK_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
        json.dump({"url": url}, f)


def webhook_post(url, text):
    body = json.dumps({"content": text[:2000], "allowed_mentions": {"parse": []}}).encode()
    req = urllib.request.Request(url, data=body, headers={
        "Content-Type": "application/json",
        "User-Agent": "DiscordBot (https://localhost, 1.2.0)"})
    for _ in range(3):
        try:
            urllib.request.urlopen(req, timeout=15).close()
            return
        except urllib.error.HTTPError as e:
            if e.code != 429:
                raise
            try:
                wait = float(e.headers.get("Retry-After", 2))
            except (TypeError, ValueError):
                wait = 2.0
            time.sleep(min(wait, 10))
    raise OSError("Discord đang giới hạn tốc độ gửi (429)")


def webhook_send(text, url=None):
    """Gửi lên webhook, tự cắt thành nhiều tin dưới 2000 ký tự (giữ khối code luôn đóng đủ).
    Lỗi thì ném ra để nơi gọi tự xử lý."""
    url = url or load_webhook()
    if not url:
        raise ValueError("Chưa cài webhook")
    carry = ""
    for part in split_text(text, 1800):
        part, carry = carry + part, ""
        if part.count("`" * 3) % 2:
            part += "\n" + "`" * 3
            carry = "`" * 3 + "\n"
        webhook_post(url, part)


def webhook_error(e):
    code = getattr(e, "code", None)
    return {401: "Webhook sai", 404: "Webhook không còn tồn tại (đã bị xóa?)"}.get(code, failure_detail(e))


def setup_webhook():
    """Mục 12: nhập URL webhook để nhận log khi tool bị văng."""
    print("Webhook gửi log về Discord khi tool bị văng hoặc thoát (không cần bot).")
    print("Tạo: Discord > Cài đặt kênh > Tích hợp > Webhook > Webhook mới > Sao chép URL.")
    print("KHÔNG gửi URL cho ai. Chữ dán vào sẽ không hiện.")
    if load_webhook():
        print(f"Đang dùng: {G}đã cài{X}. Gõ xoa để xóa webhook.")
    try:
        url = getpass.getpass("URL webhook (Enter = hủy): ").strip()
    except KeyboardInterrupt:
        print("\nĐã hủy.")
        return
    if not url:
        return
    if url.lower() == "xoa":
        try:
            os.remove(WEBHOOK_FILE)
        except OSError:
            pass
        print("Đã xóa webhook.")
        return
    if not SAFE_WEBHOOK.fullmatch(url):
        print("URL không đúng dạng https://discord.com/api/webhooks/<số>/<mã>, chưa lưu.")
        return
    try:
        webhook_send(f"✅ Webhook đã kết nối với Tool Rejoin (bản {VERSION}).", url)
    except (OSError, ValueError, http.client.HTTPException) as e:
        print("Gửi thử thất bại, chưa lưu:", webhook_error(e))
        return
    save_webhook(url)
    print("Đã lưu và gửi tin thử vào kênh.")


def crash_report(trace):
    """Lỗi trong một mục menu: gửi traceback qua webhook ở nền (nếu đã cài)."""
    if not load_webhook():
        return

    def work():
        text = "\n".join([
            "**⚠️ Lỗi trong tool (đã về menu)**",
            f"📅 {time.strftime('%d/%m/%Y')}  🕒 {time.strftime('%H:%M:%S')}",
            f"📱 Máy: {su('getprop ro.product.model') or 'không rõ'}  |  Bản {VERSION}",
            "**Lỗi:**\n" + code_block(trace.strip().splitlines()[-12:], 700),
            "**Log gần nhất:**\n" + code_block(list(recent_log)[-15:], 700)])
        try:
            webhook_send(text)
        except (OSError, ValueError, http.client.HTTPException):
            save_pending(load_pending() + [text])
    threading.Thread(target=work, daemon=True).start()


def pick_channel(token):
    """Liệt kê kênh chữ của các server có bot để chọn bằng số. Trả về (ID, tên kênh) hoặc None."""
    conf = {"token": token}
    guilds = discord_call(conf, "/users/@me/guilds")
    if not guilds:
        print("Bot chưa vào server nào. Mời bot vào server rồi chạy lại.")
        return None
    items = []
    for g in guilds[:5]:
        for c in sorted(discord_call(conf, f"/guilds/{g['id']}/channels"),
                        key=lambda c: c.get("position", 0)):
            if c["type"] == 0:
                label = f"#{c['name']}" + (f"  ({g['name']})" if len(guilds) > 1 else "")
                items.append((c["id"], label))
    items = items[:25]
    if not items:
        print("Không thấy kênh chữ nào trong server của bot.")
        return None
    for n, (_, label) in enumerate(items, 1):
        print(f"  {n}) {label}")
    pick = input("Chọn số kênh (hoặc dán ID kênh, Enter = hủy): ").strip()
    if pick.isdigit() and 1 <= int(pick) <= len(items):
        return items[int(pick) - 1]
    if pick.isdigit() and len(pick) >= 15:
        try:
            return pick, "#" + discord_call(conf, f"/channels/{pick}")["name"]
        except (OSError, ValueError, KeyError, http.client.HTTPException):
            return pick, f"ID {pick}"
    if pick:
        print("Lựa chọn không hợp lệ.")
    return None


def find_owner(conf):
    """Bot nhắn vào kênh, chờ tối đa 60 giây cho bạn gửi 1 tin để lấy ID người dùng."""
    sent = discord_call(conf, "/messages",
                        "👋 Gửi 1 tin nhắn bất kỳ vào kênh này trong 60 giây để xác nhận bạn là chủ máy.")
    last = sent["id"]
    print("Mở Discord, gửi 1 tin nhắn bất kỳ vào kênh đó (chờ 60 giây)...")
    end = time.time() + 60
    while time.time() < end:
        time.sleep(2)
        found = discord_call(conf, f"/messages?after={last}&limit=20")
        for m in sorted(found, key=lambda m: int(m["id"])):
            last = m["id"]
            if not m["author"].get("bot"):
                return m["author"]
    return None


def setup_discord():
    print("KHÔNG gửi token cho ai. Chữ dán vào sẽ không hiện.")
    token = getpass.getpass("Token bot (Enter = hủy): ").strip()
    if not token:
        return
    old = load_discord() or {}
    try:
        picked = pick_channel(token)
        if not picked:
            return
        channel = picked[0]
        conf = {"token": token, "channel": channel, "minutes": old.get("minutes", 10)}
        owner = find_owner(conf)
        if not owner:
            print("Không nhận được tin nhắn nào, chưa lưu.")
            return
        name = owner.get("global_name") or owner.get("username", "?")
        if input(f"Nhận được tin từ {name}. Đúng là bạn? (Y/n): ").strip().lower() in ("n", "no"):
            print("Đã hủy, chưa lưu.")
            return
        conf["user"] = owner["id"]
        discord_call(conf, "/messages", "✅ Bot đã kết nối với Tool Rejoin.")
    except (OSError, ValueError, KeyError, http.client.HTTPException) as e:
        print(discord_error(e))
        return
    except KeyboardInterrupt:
        print("\nĐã hủy, chưa lưu.")
        return
    save_discord(conf)
    print("Đã lưu và gửi tin thử vào kênh. Đổi số phút tự báo cáo ở mục 8.")
    print("Về menu, bot sẽ chờ lệnh: gõ !batdau trong Discord để bắt đầu rejoin.")


APK_DIR = "/sdcard/Download"
APK_PAGE = 10


def apk_names():
    """Danh sách file .apk trong Download, mới nhất trước. Dùng su nên không cần quyền bộ nhớ."""
    out = su(f"cd {APK_DIR} && ls -t | grep -i '\\.apk$'")
    return [n for n in out.splitlines() if n.strip()]


def show_name(name):
    """su đôi khi trả tên có dấu bị lệch mã, thử sửa lại để hiển thị cho đúng."""
    try:
        return name.encode("latin1").decode("utf-8")
    except (UnicodeError, ValueError):
        return name


def pm_install(cmd_path):
    r = run_quiet(["su", "-c", f"pm install -r {cmd_path}"], timeout=180,
                  text=True, errors="ignore")
    return (r.stdout + r.stderr).strip()


def install_apk_number(number):
    """Cài file APK thứ `number` của danh sách. Tên file chỉ đi trong shell (không qua Python)
    nên tên tiếng Việt hay có dấu cách cũng không bị lỗi."""
    pick = (f"cd {APK_DIR} && f=$(ls -t | grep -i '\\.apk$' | sed -n '{number}p')")
    first = run_quiet(["su", "-c", f'{pick} && [ -n "$f" ] && pm install -r "$APK_DIR/$f"'
                       .replace("$APK_DIR", APK_DIR)], timeout=180, text=True, errors="ignore")
    result = (first.stdout + first.stderr).strip()
    if "Success" not in result and any(
            k in result for k in ("Permission", "permission", "Unable to open", "No such file")):
        tmp = "/data/local/tmp/rejoin_install.apk"
        second = run_quiet(["su", "-c", f'{pick} && [ -n "$f" ] && cp "$f" {tmp} && chmod 644 {tmp} '
                            f"&& pm install -r {tmp}; rm -f {tmp}"],
                           timeout=180, text=True, errors="ignore")
        result = (second.stdout + second.stderr).strip() or result
    return result


def install_apk():
    """Mục 9: quét Download tìm file APK, chọn số để cài, Enter để về menu."""
    print(CLEAR, end="")
    print("Đang quét thư mục Download...")
    names = apk_names()
    if not names:
        print("Không thấy file .apk nào trong Download.")
        input("Nhấn Enter để về menu: ")
        return
    pages = (len(names) + APK_PAGE - 1) // APK_PAGE
    page, redraw = 0, True
    while True:
        start = page * APK_PAGE
        if redraw:
            print(CLEAR, end="")
            print(f"{C}{B}📦 File APK trong Download ({len(names)} file) - trang {page + 1}/{pages}{X}\n")
            for i, name in enumerate(names[start:start + APK_PAGE], 1):
                print(f"  {C}{i}){X} {show_name(name)}")
        redraw = False
        hint = "số = cài"
        if page + 1 < pages:
            hint += ", n = trang sau"
        if page > 0:
            hint += ", p = trang trước"
        choice = input(f"[{hint}, Enter = về menu]: ").strip().lower()
        if not choice:
            return
        if choice == "n" and page + 1 < pages:
            page, redraw = page + 1, True
        elif choice == "p" and page > 0:
            page, redraw = page - 1, True
        elif choice.isdigit() and 1 <= int(choice) <= len(names[start:start + APK_PAGE]):
            number = start + int(choice)
            print(f"Đang cài: {show_name(names[number - 1])} ...")
            result = install_apk_number(number)
            if "Success" in result:
                print("✅ Cài thành công.")
            else:
                print("❌ Cài thất bại:", result[:200] or "không có phản hồi")
                if "UPDATE_INCOMPATIBLE" in result or "signatures" in result:
                    print("Bản APK khác chữ ký với bản đang cài: gỡ app cũ rồi cài lại.")
            input("Nhấn Enter để về menu: ")
            return
        else:
            print("Lựa chọn không hợp lệ.")


def split_text(text, size=1700):
    """Cắt tin dài thành nhiều tin dưới giới hạn của Discord, ưu tiên cắt ở chỗ xuống dòng."""
    parts = []
    while text:
        if len(text) <= size:
            parts.append(text)
            break
        cut = text.rfind("\n", 0, size)
        cut = cut if cut > size // 2 else size
        parts.append(text[:cut])
        text = text[cut:].lstrip("\n")
    return parts


def failure_detail(e):
    """Mô tả lỗi gửi Discord: mã lỗi, loại lỗi và lời nhắn Discord trả về (nếu có)."""
    detail = ""
    if isinstance(e, urllib.error.HTTPError):
        try:
            detail = json.loads(e.read().decode("utf-8", "ignore")).get("message", "")
        except (OSError, ValueError, AttributeError):
            pass
    return f"{type(e).__name__}: {e}" + (f" | Discord: {detail}" if detail else "")


def choose_send_channel(conf):
    """Chọn kênh gửi tin và lưu lại để lần sau không phải chọn nữa. Trả về True nếu có kênh."""
    try:
        picked = pick_channel(conf["token"])
    except (OSError, ValueError, KeyError, http.client.HTTPException) as e:
        print("❌ Không lấy được danh sách kênh:", discord_error(e))
        print("Log:", failure_detail(e))
        return False
    if not picked:
        return False
    conf["send_channel"], conf["send_channel_name"] = picked
    save_discord(conf)
    print(f"Đã nhớ kênh gửi: {picked[1]}")
    return True


def send_discord():
    """Mục 10: nhập nội dung rồi gửi vào kênh Discord đã chọn (kênh được nhớ cho lần sau)."""
    print(CLEAR, end="")
    print(f"{C}{B}📨 Gửi tin lên Discord{X}\n")
    conf = load_discord()
    if not conf:
        print("Chưa cài bot Discord, vào mục 7 trước.")
        input("Nhấn Enter để về menu: ")
        return
    if not conf.get("send_channel") and not choose_send_channel(conf):
        input("Nhấn Enter để về menu: ")
        return
    while True:
        print(f"Kênh gửi: {G}{conf.get('send_channel_name', conf['send_channel'])}{X}")
        text = read_paste("Nội dung (gõ !kenh để đổi kênh, Enter trống = hủy): ").strip()
        if text.lower() == "!kenh":
            choose_send_channel(conf)
            continue
        break
    if not text:
        return
    target = dict(conf, channel=conf["send_channel"])
    parts = split_text(text, 1900)
    sent = 0
    try:
        for part in parts:
            discord_call(target, "/messages", part, plain=True)
            sent += 1
        print(f"✅ Đã gửi{f' ({sent} tin)' if sent > 1 else ''} vào {conf.get('send_channel_name', '')}.")
    except (OSError, ValueError, KeyError, http.client.HTTPException) as e:
        print(f"❌ Gửi thất bại ({sent}/{len(parts)} tin đã gửi): {discord_error(e)}")
        print("Log:", failure_detail(e))
        log("Gửi Discord lỗi: " + failure_detail(e))
        if getattr(e, "code", None) in (403, 404):
            print("Gợi ý: vào mục 10, gõ !kenh để chọn lại kênh, hoặc kiểm tra quyền của bot.")
    input("Nhấn Enter để về menu: ")


def update_exit():
    """Phím u: thoát tool và xóa file rejoin.py cũ (cả bản chép trong Download) để tải bản mới
    mà không bị đổi tên thành 'rejoin (1).py'. Cài đặt, cookie, Discord được giữ nguyên."""
    me = os.path.abspath(__file__)
    old = su(f"find {APK_DIR} -maxdepth 1 -type f -iname 'rejoin*.py'").splitlines()
    print(CLEAR, end="")
    print(f"{C}{B}🔄 Thoát để cập nhật{X}\n")
    print("Sẽ xóa các file:")
    for path in [me] + old:
        print(f"  - {path}")
    print("Giữ nguyên: cài đặt, cookie, Discord, script đã lưu.")
    if input("Xóa và thoát? (y/N): ").strip().lower() not in ("y", "yes", "có", "co"):
        print("Đã hủy.")
        return False
    su(f"find {APK_DIR} -maxdepth 1 -type f -iname 'rejoin*.py' -delete")
    try:
        os.remove(me)
    except OSError as e:
        print("Không xóa được file đang chạy:", e)
        return False
    return True


def crash(e):
    """Lỗi bất ngờ trong một mục: ghi chi tiết vào ~/.rejoin.log rồi quay về menu thay vì thoát."""
    import traceback
    try:
        with open(os.path.expanduser("~/.rejoin.log"), "a", encoding="utf-8") as f:
            f.write(f"[{time.strftime('%d/%m %H:%M:%S')}]\n{traceback.format_exc()}\n")
    except OSError:
        pass
    crash_report(traceback.format_exc())
    print(f"\n⚠️ Lỗi: {type(e).__name__}: {e}")
    print("Chi tiết lưu trong ~/.rejoin.log (gửi file này cho mình nếu lỗi lặp lại).")
    try:
        input("Nhấn Enter để về menu: ")
    except EOFError:
        pass


SETUP_PREFIX = "RJ1-"
KDF_ROUNDS = 200_000
SAFE_LINK = re.compile(r"[A-Za-z0-9:/?=&.\-_%~+]{1,500}")
SAFE_COOKIE = re.compile(r"[\x21-\x7e]{20,4000}")
SAFE_TOKEN = re.compile(r"[\w.\-]{20,200}")
SAFE_ID = re.compile(r"[0-9]{15,25}")
SAFE_NAME = re.compile(r"[\w#\-\s()]{1,100}")


class BadPassword(ValueError):
    pass


def keystream(key, length):
    out, counter = bytearray(), 0
    while len(out) < length:
        out += hmac.new(key, counter.to_bytes(8, "big"), hashlib.sha256).digest()
        counter += 1
    return bytes(out[:length])


def seal_setup(data, password):
    """Nén rồi mã hóa bằng mật khẩu: PBKDF2 tạo khóa, dòng khóa từ HMAC-SHA256, thẻ HMAC để biết
    sai mật khẩu hoặc mã bị sửa. Chỉ dùng thư viện chuẩn vì Termux không có sẵn thư viện mã hóa."""
    salt = os.urandom(16)
    key = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, KDF_ROUNDS, 64)
    plain = zlib.compress(json.dumps(data, separators=(",", ":")).encode("utf-8"), 9)
    body = bytes(a ^ b for a, b in zip(plain, keystream(key[:32], len(plain))))
    tag = hmac.new(key[32:], b"RJ1" + salt + body, hashlib.sha256).digest()
    return SETUP_PREFIX + base64.urlsafe_b64encode(salt + tag + body).decode().rstrip("=")


def unseal_setup(code, password):
    code = "".join(code.split())
    if not code.startswith(SETUP_PREFIX):
        raise ValueError("Đây không phải mã của tool (phải bắt đầu bằng RJ1-)")
    part = code[len(SETUP_PREFIX):]
    try:
        raw = base64.urlsafe_b64decode(part + "=" * (-len(part) % 4))
    except ValueError:
        raise ValueError("Mã bị sai ký tự, hãy copy lại cho đủ")
    if len(raw) < 49:
        raise ValueError("Mã quá ngắn, có thể thiếu ký tự khi copy")
    salt, tag, body = raw[:16], raw[16:48], raw[48:]
    key = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, KDF_ROUNDS, 64)
    if not hmac.compare_digest(tag, hmac.new(key[32:], b"RJ1" + salt + body, hashlib.sha256).digest()):
        raise BadPassword("Sai mật khẩu, hoặc mã bị thiếu/sai ký tự")
    plain = bytes(a ^ b for a, b in zip(body, keystream(key[:32], len(body))))
    try:
        d = zlib.decompressobj()
        text = d.decompress(plain, 100_000)
        if d.unconsumed_tail:
            raise ValueError
        return json.loads(text.decode("utf-8"))
    except (zlib.error, UnicodeError, ValueError):
        raise ValueError("Dữ liệu trong mã bị hỏng")


def collect_setup():
    """Gom cài đặt của máy này: bản Roblox, place, cookie, Discord. Không gồm script ở mục 5."""
    s = load_settings()
    data = {"v": 1, "pkg": s["pkg"], "link": s["link"]}
    try:
        with open(COOKIE_FILE) as f:
            cookie = f.read().strip()
        if cookie:
            data["cookie"] = cookie
    except OSError:
        pass
    conf = load_discord()
    if conf:
        data["discord"] = {k: conf[k] for k in
                           ("token", "channel", "user", "minutes", "send_channel", "send_channel_name") if k in conf}
    hook = load_webhook()
    if hook:
        data["webhook"] = hook
    current = load_settings()
    minutes, ram = reset_conf(current)
    if minutes or ram:
        data["reset_min"], data["reset_ram"], data["reset_on"] = minutes, ram, reset_enabled(current)
    return data


def validate_setup(data):
    """Kiểm tra chặt dữ liệu trong mã trước khi dùng. Link và cookie đi vào lệnh shell/HTTP nên chỉ nhận
    ký tự an toàn, để mã từ người khác không chèn được lệnh."""
    if not isinstance(data, dict) or data.get("v") != 1:
        raise ValueError("Mã thuộc phiên bản khác, không dùng được")
    pkg, link = data.get("pkg"), data.get("link")
    if pkg not in (PKG_VNG, PKG_GLOBAL):
        raise ValueError("Bản Roblox trong mã không hợp lệ")
    if not isinstance(link, str) or not SAFE_LINK.fullmatch(link):
        raise ValueError("Link game trong mã không an toàn")
    clean = {"pkg": pkg, "link": link}
    if data.get("cookie") is not None:
        if not isinstance(data["cookie"], str) or not SAFE_COOKIE.fullmatch(data["cookie"]):
            raise ValueError("Cookie trong mã không hợp lệ")
        clean["cookie"] = data["cookie"]
    d = data.get("discord")
    if d is not None:
        ok = isinstance(d, dict)
        ok = ok and isinstance(d.get("token"), str) and SAFE_TOKEN.fullmatch(d["token"])
        ok = ok and all(isinstance(d.get(k), str) and SAFE_ID.fullmatch(d[k]) for k in ("channel", "user"))
        minutes = d.get("minutes", 10) if ok else 10
        ok = ok and isinstance(minutes, int) and not isinstance(minutes, bool) and 0 <= minutes <= 1440
        if not ok:
            raise ValueError("Thông tin Discord trong mã không hợp lệ")
        conf = {"token": d["token"], "channel": d["channel"], "user": d["user"], "minutes": minutes}
        if isinstance(d.get("send_channel"), str) and SAFE_ID.fullmatch(d["send_channel"]):
            conf["send_channel"] = d["send_channel"]
            name = d.get("send_channel_name")
            if isinstance(name, str) and SAFE_NAME.fullmatch(name):
                conf["send_channel_name"] = name
        clean["discord"] = conf
    hook = data.get("webhook")
    if hook is not None:
        if not isinstance(hook, str) or not SAFE_WEBHOOK.fullmatch(hook):
            raise ValueError("Webhook trong mã không hợp lệ")
        clean["webhook"] = hook
    for key, lo, hi in (("reset_min", MIN_RESET_MIN, 1440), ("reset_ram", 200, 4000)):
        v = data.get(key)
        if v is not None:
            if not isinstance(v, int) or isinstance(v, bool) or not (v == 0 or lo <= v <= hi):
                raise ValueError("Cài đặt reset Roblox trong mã không hợp lệ")
            clean[key] = v
    on = data.get("reset_on")
    if on is not None:
        if not isinstance(on, bool):
            raise ValueError("Cài đặt reset Roblox trong mã không hợp lệ")
        clean["reset_on"] = on
    return clean


def describe_setup(data):
    place = "King Legacy" if data["link"] == build_link("") else "Tùy chọn"
    discord = data.get("discord")
    return [f"Bản Roblox: {'VNG' if data['pkg'] == PKG_VNG else 'Quốc tế'}",
            f"Place: {place}",
            "Cookie: " + ("có" if data.get("cookie") else "không có"),
            "Discord: " + (f"có (báo cáo {'mỗi %d phút' % discord.get('minutes', 10) if discord.get('minutes', 10) else 'tắt'})"
                           if discord else "không có"),
            "Webhook gửi log: " + ("có" if data.get("webhook") else "không có"),
            "Reset Roblox giảm RAM: " + reset_text(data)]


def apply_setup(clean):
    save_settings(pkg=clean["pkg"], link=clean["link"])
    if "cookie" in clean:
        with os.fdopen(os.open(COOKIE_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
            f.write(clean["cookie"])
    if "discord" in clean:
        save_discord(clean["discord"])
    if "webhook" in clean:
        save_webhook(clean["webhook"])
    resets = {k: clean[k] for k in ("reset_on", "reset_min", "reset_ram") if k in clean}
    if resets:
        save_settings(**resets)


def copy_clipboard(text):
    if not shutil.which("termux-clipboard-set"):
        return False
    try:
        return subprocess.run(["termux-clipboard-set"], input=text, text=True, timeout=15,
                              capture_output=True).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def export_setup():
    data = collect_setup()
    print("\nMã sẽ chứa:")
    for line in describe_setup(data):
        print(f"  - {line}")
    print("  (không gồm script ở mục 5)")
    print(f"\n{Y}Mã có token bot, webhook và cookie nên được mã hóa bằng mật khẩu bạn đặt.")
    print(f"Đừng gửi mã và mật khẩu cùng một chỗ.{X}")
    password = getpass.getpass("Đặt mật khẩu (từ 6 ký tự, Enter = hủy): ")
    if not password:
        print("Đã hủy.")
        return
    if len(password) < 6:
        print("Mật khẩu quá ngắn.")
        return
    if getpass.getpass("Nhập lại mật khẩu: ") != password:
        print("Hai lần nhập không khớp.")
        return
    print("Đang mã hóa...")
    code = seal_setup(data, password)
    print(f"\n{G}{code}{X}\n")
    if copy_clipboard(code):
        print("✅ Đã copy mã vào bộ nhớ tạm. Dán đi đâu đó để lưu lại.")
    else:
        print("Không tự copy được (cần app Termux:API). Giữ ngón tay trên mã để chọn rồi copy.")


def import_setup(code=None, auto=False):
    """Dán mã để cài lại. auto=True (hỏi lúc mở tool): đã dán mã thì ghi thẳng vào cài đặt, không hỏi ghi đè."""
    if code is None:
        code = read_paste("Dán mã (Enter = hủy): ")
    code = code.strip()
    if not code:
        print("Đã hủy.")
        return
    data = None
    for attempt in range(3):
        password = getpass.getpass("Mật khẩu: ")
        if not password:
            print("Đã hủy.")
            return
        try:
            data = unseal_setup(code, password)
            break
        except BadPassword as e:
            print(f"❌ {e}" + (f" (còn {2 - attempt} lần)" if attempt < 2 else ""))
        except ValueError as e:
            print(f"❌ {e}")
            return
    if data is None:
        return
    try:
        clean = validate_setup(data)
    except ValueError as e:
        print(f"❌ {e}")
        return
    print("\nMã này sẽ cài:")
    for line in describe_setup(clean):
        print(f"  - {line}")
    if not auto and input("Ghi đè cài đặt hiện tại? (Y/n): ").strip().lower() in ("n", "no"):
        print("Đã hủy.")
        return
    apply_setup(clean)
    print("✅ Đã cài đặt xong.")
    if "cookie" in clean:
        try:
            print(f"Tài khoản: {Account(clean['cookie']).name}")
        except (OSError, ValueError, KeyError):
            print("⚠️ Cookie không dùng được ngay (hết hạn hoặc mất mạng). Nhập lại ở mục 4 nếu cần.")
        if input("Đăng nhập cookie này vào app Roblox? (y/N): ").strip().lower() in ("y", "yes", "có", "co"):
            login_app(clean["pkg"], clean["cookie"])
    if "discord" in clean:
        print("Bot Discord đã cài, về menu bot sẽ tự bật. Gõ !batdau trong Discord để chạy từ xa.")


def offer_import_setup():
    """Mở tool: hỏi có dán mã cài đặt không. Enter = không; dán mã thì cài thẳng vào cài đặt."""
    if not sys.stdin.isatty():
        return
    print(f"{C}{B}🔑 Dán mã cài đặt?{X} Enter = bỏ qua (mã tạo ở mục 11)")
    try:
        code = read_paste("Mã: ").strip()
        print()
        if code:
            import_setup(code, auto=True)
            time.sleep(1.5)
    except (KeyboardInterrupt, EOFError):
        print()
    except Exception as e:
        print(f"⚠️ Không cài được từ mã: {type(e).__name__}: {e}")
        time.sleep(2)


def setup_code_menu():
    """Mục 11: tạo mã từ cài đặt hiện tại, hoặc dán mã để cài lại trên máy mới."""
    print(CLEAR, end="")
    print(f"{C}{B}🔑 Mã cài đặt{X}\n")
    print(f"  {C}1){X} 📤 Tạo mã từ cài đặt của máy này")
    print(f"  {C}2){X} 📥 Dán mã để cài lại trên máy mới")
    choice = input("Chọn (Enter = về menu): ").strip()
    if not choice:
        return
    if choice == "1":
        export_setup()
    elif choice == "2":
        import_setup()
    else:
        print("Chỉ nhập 1 hoặc 2.")
    input("Nhấn Enter để về menu: ")


def cam_menu():
    """Mục 8: chụp thử màn hình và đặt số phút tự báo cáo lên Discord."""
    conf = load_discord()
    now = "chưa cài Discord" if not conf else (
        "tắt" if not conf.get("minutes", 10) else f"mỗi {conf.get('minutes', 10)} phút")
    print("[1] 📷 Chụp Test")
    print(f"[2] ⏰ Số phút tự báo cáo (đang: {now})")
    choice = input("Chọn (Enter = 1): ").strip() or "1"
    if choice == "1":
        test_capture()
    elif choice == "2":
        if not conf:
            print("Chưa cài Discord ở mục 7.")
            return
        value = input("Tự gửi mỗi mấy phút (Enter = giữ nguyên, 0 = tắt): ").strip()
        if not value:
            return
        if not value.isdigit():
            print("Chỉ nhập số.")
            return
        conf["minutes"] = int(value)
        save_discord(conf)
        if bot:
            bot.conf["minutes"] = conf["minutes"]
        print("Đã tắt báo cáo định kỳ." if conf["minutes"] == 0
              else f"Đã lưu: báo cáo mỗi {conf['minutes']} phút.")
    else:
        print("Chỉ nhập 1 hoặc 2.")


def test_capture():
    conf = load_discord()
    lines = []

    def step(text):
        lines.append(text)
        print(text)

    step("Bắt đầu chụp test...")
    data, err = screenshot_png()
    if err:
        step(f"❌ Chụp thất bại: {err}")
    else:
        step(f"✅ Chụp thành công ({len(data)} byte)")

    if not conf:
        step("⚠️ Chưa cài Discord ở mục 7, không gửi được.")
    else:
        step("Đang gửi lên Discord...")
        text = "**📷 Test cam**\n" + "\n".join(lines)
        try:
            discord_call(conf, "/messages", text, data)
            step("✅ Đã gửi lên Discord.")
        except (OSError, ValueError, http.client.HTTPException) as e:
            step(f"❌ Gửi Discord thất bại: {discord_error(e)}")
            try:
                discord_call(conf, "/messages", "**📷 Test cam**\n" + "\n".join(lines))
            except (OSError, ValueError, http.client.HTTPException):
                pass

    input("Xong, nhấn Enter để về menu: ")


def watch_keyboard(end):
    while not end.is_set():
        if select.select([sys.stdin], [], [], 0.5)[0]:
            line = sys.stdin.readline()
            if not line:
                return
            if line.strip().lower() == "q":
                open(STOP, "w").close()
                return


def build_cfg():
    cfg = load_settings()
    cfg["account"] = saved_account()
    cfg["device"] = su("getprop ro.product.model")
    return cfg


def keep_awake():
    run_quiet("termux-wake-lock", shell=True)
    su("dumpsys deviceidle whitelist +com.termux")


def stop_bot(quiet=False):
    global bot
    if bot:
        bot.close(quiet)
        bot = None


def start_bot():
    """Bật bot Discord (nếu đã cài) ngay từ menu để nhận lệnh, kể cả !batdau."""
    global bot
    stop_bot(quiet=True)
    conf = load_discord()
    if conf:
        keep_awake()    # giữ máy thức để bot còn nghe lệnh khi tắt màn hình
        bot = DiscordBot(conf, build_cfg())


def ask_menu(prompt):
    """Chờ bạn chọn số, hoặc lệnh !batdau từ Discord (trả về "1" để bắt đầu rejoin)."""
    if not sys.stdin.isatty():
        return input(prompt)
    print(prompt, end="", flush=True)
    menu_wait.set()
    try:
        while True:
            if start_request.is_set():
                start_request.clear()
                print("\n[Discord] !batdau")
                return "1"
            if select.select([sys.stdin], [], [], 0.5)[0]:
                line = sys.stdin.readline()
                if not line:
                    raise EOFError
                return line.rstrip("\n")
    finally:
        menu_wait.clear()


def start():
    global tries, last_note, running, interrupted_state
    cfg = load_settings()
    if not su(f"pm path {cfg['pkg']}"):
        print("Máy chưa cài bản Roblox này. Đổi ở mục 2.")
        if bot:
            bot.post("⚠️ Máy chưa cài bản Roblox này. Đổi bản ở mục 2 trên máy.")
        return
    cfg["account"] = saved_account()
    tries, last_note = 0, None
    for event in (disconnected, joined, note_done):
        event.clear()
    if os.path.exists(STOP):
        os.remove(STOP)
    setup_termux_api()
    print("Gõ q rồi Enter để dừng và về menu.")
    end = threading.Event()
    keyboard = threading.Thread(target=watch_keyboard, args=(end,), daemon=True)
    keyboard.start()
    keep_awake()
    force_rejoin.clear()
    cfg["device"] = su("getprop ro.product.model")
    running = True
    if bot:
        bot.cfg = cfg
        bot.post(report(cfg, "▶️ Bắt đầu rejoin"))
    try:
        run(cfg)
    except (Stop, KeyboardInterrupt):
        pass
    except BaseException:
        interrupted_state = (f"Đang chạy rejoin, trạng thái cuối: "
                             f"{last_note[0] if last_note else 'đang khởi động'} (số lần thử: {tries})")
        raise
    finally:
        running = False
        su("pkill -f 'logcat -v brie[f]'")
        su(f"am force-stop {cfg['pkg']}")
        notify("⏹️ Đã dừng", ongoing=False)
        note_done.wait(20)
        if bot:
            bot.post(report(cfg, "⏹️ Rejoin đã dừng") + "\nGõ !batdau để chạy lại.")
        else:
            run_quiet("termux-wake-unlock", shell=True)
        end.set()
        keyboard.join(2)


class Terminated(BaseException):
    """Hệ thống gửi tín hiệu tắt (SIGTERM/SIGHUP): Android đóng Termux, hoặc phiên bị đóng."""


def on_signal(signum, frame):
    raise Terminated(signal.Signals(signum).name)


def last_lines(path, n=15):
    try:
        with open(path, encoding="utf-8", errors="ignore") as f:
            return [l.rstrip("\n") for l in f.readlines()[-n:]]
    except OSError:
        return []


def code_block(lines, limit):
    """Ghép các dòng log thành khối code, giữ phần cuối nếu dài quá giới hạn của Discord."""
    text = "\n".join(lines).replace("`" * 3, "'" * 3)
    if len(text) > limit:
        text = "…" + text[-limit:]
    return "`" * 3 + "\n" + text + "\n" + "`" * 3 if text.strip() else "(không có log)"


def exit_report(reason, trace=""):
    """Gửi lý do thoát và log gần nhất qua webhook. Không bao giờ làm hỏng việc thoát;
    gửi lỗi (mất mạng...) thì để dành, lần mở sau gửi lại."""
    if not load_webhook():
        return
    state = interrupted_state or "Không chạy rejoin lúc thoát"
    head = ["**🔴 Tool đã thoát**", f"❓ Lý do: {reason}",
            f"📅 {time.strftime('%d/%m/%Y')}  🕒 {time.strftime('%H:%M:%S')}",
            f"📱 Máy: {su('getprop ro.product.model') or 'không rõ'}  |  Bản {VERSION}",
            f"📊 {state}"]
    parts = ["\n".join(head)]
    if trace:
        parts.append("**Lỗi:**\n" + code_block(trace.strip().splitlines()[-10:], 450))
    parts.append("**Log gần nhất:**\n" + code_block(list(recent_log)[-15:], 700))
    text = "\n".join(parts)
    try:
        webhook_send(text)
    except (OSError, ValueError, http.client.HTTPException) as e:
        print("Không gửi được báo cáo thoát qua webhook:", webhook_error(e))
        save_pending(load_pending() + [text])


PENDING = os.path.expanduser("~/.rejoin.pending")   # báo cáo chưa gửi được (mất mạng...), gửi lại lần sau
hb_stop = threading.Event()
hb_thread = None
session_start = ""


def read_alive():
    """Đọc file đánh dấu của lần chạy trước. Trả về dict, hoặc None nếu lần trước thoát bình thường."""
    try:
        with open(ALIVE, encoding="utf-8") as f:
            raw = f.read().strip()
    except OSError:
        return None
    try:
        info = json.loads(raw)
        return info if isinstance(info, dict) else {"start": raw}
    except ValueError:
        return {"start": raw}        # file kiểu cũ (bản < 1.9) chỉ có giờ mở


def mem_available_mb():
    try:
        with open("/proc/meminfo") as f:
            for line in f:
                if line.startswith("MemAvailable"):
                    return int(line.split()[1]) // 1024
    except (OSError, ValueError, IndexError):
        pass
    return None


def own_rss_mb():
    """RAM mà chính tool Python đang dùng (để biết tool có phình bộ nhớ dần không)."""
    try:
        with open("/proc/self/status") as f:
            for line in f:
                if line.startswith("VmRSS"):
                    return int(line.split()[1]) // 1024
    except (OSError, ValueError, IndexError):
        pass
    return None


TERMUX_PKG = "com.termux"


def protect_termux():
    """Dùng root giảm khả năng Android giết Termux khi chạy nền. Làm tốt nhất có thể, không báo lỗi.
    - tắt bộ giết tiến trình con (phantom process killer, Android 12+)
    - cho Termux vào nhóm 'active' và cho phép chạy nền
    - hạ oom_score_adj của Termux và tool xuống thấp (Android có thể đặt lại, nên làm lại mỗi phút)"""
    su("; ".join([
        "settings put global settings_enable_monitor_phantom_procs false",
        "device_config put activity_manager max_phantom_processes 2147483647",
        f"am set-standby-bucket {TERMUX_PKG} active",
        f"cmd appops set {TERMUX_PKG} RUN_IN_BACKGROUND allow",
        f"cmd appops set {TERMUX_PKG} RUN_ANY_IN_BACKGROUND allow",
    ]))
    protect_oom()


def protect_oom():
    su(f"for p in $(pidof {TERMUX_PKG}) {os.getpid()}; do echo -900 > /proc/$p/oom_score_adj; done")


def write_alive():
    """Ghi 'nhịp tim': giờ, pin, RAM trống, trạng thái. Nếu tool bị giết đột ngột, đây là
    dấu vết cuối cùng còn lại để đoán nguyên nhân ở lần mở sau."""
    battery = su("cat /sys/class/power_supply/battery/capacity 2>/dev/null").strip()
    state = (f"Đang rejoin: {last_note[0]} (số lần thử: {tries})" if running and last_note
             else "Đang rejoin" if running else "Đang ở menu")
    data = {"start": session_start, "beat": time.time(), "state": state,
            "battery": int(battery) if battery.isdigit() else None, "mem": mem_available_mb(),
            "rss": own_rss_mb()}
    tmp = ALIVE + ".tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(data, f)
        os.replace(tmp, ALIVE)       # ghi nguyên tử, bị tắt giữa chừng cũng không hỏng file
    except OSError:
        pass


def heartbeat():
    while not hb_stop.is_set():
        write_alive()
        protect_oom()
        hb_stop.wait(60)


EXIT_MEANING = {
    "LOW_MEMORY": "Android giết Termux vì thiếu RAM (lmkd)",
    "SIGNALED": "Termux bị giết bằng tín hiệu (status 9 = SIGKILL): Android hoặc một app/lệnh khác giết",
    "CRASH_NATIVE": "Termux bị crash native (lỗi tầng C/C++)",
    "CRASH": "Termux bị crash (lỗi Java)",
    "ANR": "Termux bị treo (ANR) nên hệ thống đóng",
    "EXCESSIVE_RESOURCE_USAGE": "Termux dùng tài nguyên quá mức nên bị đóng",
    "USER_REQUESTED": "Có người hoặc lệnh yêu cầu đóng app (vuốt đóng, hoặc force-stop)",
    "USER_STOPPED": "App bị dừng bằng force-stop",
    "EXIT_SELF": "Termux tự thoát (đóng hết phiên hoặc bấm Exit)",
    "FREEZER": "Termux bị Android đóng băng (app freezer)",
    "DEPENDENCY_DIED": "Một tiến trình mà Termux phụ thuộc đã chết",
    "OTHER": "Android ghi nhận là 'khác', không nêu rõ lý do",
}


def parse_exit_info(text, beat=None):
    """Đọc kết quả `dumpsys activity exit-info`, lấy bản ghi mới nhất xảy ra sau lần còn sống cuối."""
    for block in re.split(r"ApplicationExitInfo #\d+:", text)[1:]:
        ts = re.search(r"timestamp=(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)", block)
        reason = re.search(r"reason=(\d+) \((\w+)\)", block)
        if not ts or not reason:
            continue
        try:
            when = time.mktime(time.strptime(ts.group(1), "%Y-%m-%d %H:%M:%S"))
        except ValueError:
            continue
        if beat and when < beat - 60:
            continue                 # bản ghi cũ hơn lần chạy trước
        get = lambda key: (re.search(key + r"=(\S+)", block) or [None, None])[1]
        name, status, importance, rss = reason.group(2), get("status"), get("importance"), get("rss")
        desc = (re.search(r"description=(.*?)(?:\s+state=|\s+trace=|$)", block, re.M) or [None, ""])[1].strip()
        parts = [f"{name} (mã {reason.group(1)})"]
        if status:
            parts.append(f"status={status}")
        if importance:
            parts.append(f"ưu tiên={importance}")
        if rss:
            parts.append(f"RAM dùng={rss}")
        if desc and desc != "null":
            parts.append(f"mô tả: {desc[:80]}")
        return {"summary": ", ".join(parts), "time": ts.group(1),
                "meaning": EXIT_MEANING.get(name, f"Android ghi nhận lý do: {name}")}
    return None


def exit_info(beat):
    try:
        r = run_quiet(["su", "-c", f"dumpsys activity exit-info {TERMUX_PKG}"], timeout=25,
                      text=True, errors="ignore")
        return parse_exit_info(r.stdout or "", beat)
    except (OSError, subprocess.TimeoutExpired):
        return None


STRONG_KILL = re.compile(r"lmkd|lowmemory|Killing|oom|out of memory|Fatal signal|FATAL EXCEPTION|"
                         r"am_crash|am_anr|force.stop|phantom|signal 9|SIGKILL", re.IGNORECASE)
DIED = re.compile(r"am_proc_died: \[\d+,(\d+),com\.termux,(\d+),(\d+)\]")


def line_time(line):
    """Giờ của dòng logcat dạng 'MM-DD HH:MM:SS' (không có năm nên lấy năm hiện tại)."""
    m = re.match(r"(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d)", line)
    if not m:
        return None
    try:
        mo, d, h, mi, sec = map(int, m.groups())
        return time.mktime((time.localtime().tm_year, mo, d, h, mi, sec, 0, 0, -1))
    except (ValueError, OverflowError):
        return None


def kill_evidence(beat=None):
    """Lấy dấu vết quanh lúc tool ngừng chạy (từ trước nhịp tim cuối 30 giây), trong logcat và dmesg.
    Chỉ giữ các dòng liên quan đến Termux/python; bỏ termux.api vì nó bị dọn bình thường."""
    out, since = [], (beat - 30 if beat else None)
    try:
        r = run_quiet(["su", "-c", "logcat -d -b all -v threadtime 2>/dev/null | grep -iE "
                       "'lmkd|lowmemory|am_kill|am_proc_died|Killing|Fatal signal|FATAL EXCEPTION|am_crash|"
                       "am_anr|force.stop|phantom|out of memory|oom|signal 9|has died' "
                       "| grep -iE 'termux|python' | tail -n 80"], timeout=25, text=True, errors="ignore")
        for line in (r.stdout or "").splitlines():
            when = line_time(line)
            if "termux.api" in line or not line.strip() or (since and (when is None or when < since)):
                continue
            out.append(line.strip()[:150])
    except (OSError, subprocess.TimeoutExpired):
        pass
    try:   # dmesg: OOM killer của kernel (nếu máy cho đọc)
        r = run_quiet(["su", "-c", "dmesg 2>/dev/null | grep -iE 'out of memory|oom-kill|killed process|"
                       "oom_reaper|lowmemory' | tail -n 20"], timeout=15, text=True, errors="ignore")
        with open("/proc/uptime") as f:
            boot = time.time() - float(f.read().split()[0])
        for line in (r.stdout or "").splitlines():
            m = re.match(r"\s*\[\s*(\d+\.\d+)\]", line)
            if m and (not since or boot + float(m.group(1)) >= since):
                out.append("kernel: " + line.strip()[:140])
    except (OSError, ValueError, IndexError, subprocess.TimeoutExpired):
        pass
    return out[-6:]


def describe_death(evidence):
    """Từ dòng am_proc_died của com.termux, cho biết lúc nào và Termux đang ở trạng thái nào."""
    for line in reversed(evidence):
        m = DIED.search(line)
        if m:
            adj, when = int(m.group(2)), line[6:14]
            state = ("đang chạy dịch vụ nền (Android coi là app đang dùng, không phải app nhàn rỗi bị dọn)"
                     if adj <= 250 else "đang nhàn rỗi (bị dọn như bình thường)")
            return f"Termux chết lúc {when}, {state}"
    return None


def diagnose(info):
    """Từ dấu vết cuối cùng, đoán nguyên nhân bị tắt đột ngột. Trả về (dòng mô tả, nghi vấn, bằng chứng)."""
    now = time.time()
    beat = info.get("beat")
    lines, suspects, evidence = [], [], []
    rebooted = False
    if beat:
        gone = max(0, int((now - beat) // 60))
        lines.append(f"💓 Còn sống lần cuối: {time.strftime('%d/%m %H:%M:%S', time.localtime(beat))} (cách đây {gone} phút)")
        try:
            with open("/proc/uptime") as f:
                boot = now - float(f.read().split()[0])
            rebooted = boot > beat - 5
        except (OSError, ValueError, IndexError):
            pass
    if info.get("state"):
        lines.append(f"📊 Lúc đó: {info['state']}")
    extra = []
    if info.get("battery") is not None:
        extra.append(f"🔋 Pin: {info['battery']}%")
    if info.get("mem") is not None:
        extra.append(f"🧠 RAM trống: {info['mem']} MB")
    if info.get("rss") is not None:
        extra.append(f"🐍 Tool dùng: {info['rss']} MB")
    if extra:
        lines.append("  ".join(extra) + " (đo lúc còn sống lần cuối)")
    if rebooted:
        suspects.append("Máy đã khởi động lại sau thời điểm đó (tắt nguồn, treo máy, hoặc hết pin)")
    else:
        record = exit_info(beat)
        if record:
            lines.append(f"🧾 Android ghi nhận ({record['time']}): {record['summary']}")
            suspects.append(record["meaning"])
        evidence = kill_evidence(beat)
        death = describe_death(evidence)
        if death:
            lines.append("☠️ " + death)
        if not record:
            if any(STRONG_KILL.search(l) for l in evidence):
                suspects.append("Có dấu vết bị giết (xem phần dấu vết bên dưới)")
            elif death:
                suspects.append("Termux chết nhưng logcat không ghi ai giết (không thấy lmkd, lệnh kill hay OOM): "
                                "chưa rõ nguyên nhân, cần bản ghi exit-info (bản 1.9.1 trở lên)")
    if info.get("battery") is not None and info["battery"] <= 5:
        suspects.append(f"Pin gần cạn ({info['battery']}%) nên máy có thể đã tự tắt")
    if info.get("mem") is not None and info["mem"] < 300:
        suspects.append(f"RAM trống thấp ({info['mem']} MB) nên Android dễ giết Termux")
    if not suspects:
        suspects.append("Chưa rõ: nhiều khả năng Android giết Termux chạy nền, hoặc bạn vuốt đóng app")
    return lines, suspects, evidence


def load_pending():
    try:
        with open(PENDING, encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, list) else []
    except (OSError, ValueError):
        return []


def save_pending(items):
    items = items[-20:]          # chỉ giữ 20 báo cáo mới nhất, khỏi phình file khi chưa cài webhook
    try:
        if items:
            with open(PENDING, "w", encoding="utf-8") as f:
                json.dump(items, f)
        elif os.path.exists(PENDING):
            os.remove(PENDING)
    except OSError:
        pass


def flush_pending():
    """Gửi các báo cáo còn tồn qua webhook. Gửi lỗi (mất mạng...) thì giữ lại, lần mở sau gửi tiếp."""
    items = load_pending()
    while items and load_webhook():
        try:
            webhook_send(items[0])
        except (OSError, ValueError, http.client.HTTPException) as e:
            log("Chưa gửi được báo cáo qua webhook (sẽ gửi lại lần sau): " + webhook_error(e))
            return
        items.pop(0)
        save_pending(items)


def report_unclean_exit():
    """Lần trước bị tắt đột ngột (SIGKILL, hết pin, khởi động lại...) nên không kịp báo:
    phân tích dấu vết còn lại, lưu báo cáo rồi gửi lên Discord ở nền (không làm chậm menu)."""
    info = read_alive()
    items = load_pending()
    if info is not None:
        lines, suspects, evidence = diagnose(info)
        text = ["**⚠️ Lần chạy trước bị tắt đột ngột**, không kịp báo lý do.",
                f"🕒 Mở lúc: {info.get('start') or 'không rõ'}"] + lines
        text.append("🔎 **Nghi vấn:**\n" + "\n".join(f"- {x}" for x in suspects))
        if evidence:
            text.append("**Dấu vết hệ thống:**\n" + code_block(evidence, 350))
        text.append("**Log lúc đó:**\n" + code_block(last_lines(RUN_LOG), 650))
        items.append("\n".join(text))
        save_pending(items)
    if items:
        threading.Thread(target=flush_pending, daemon=True).start()


def start_session():
    """Đánh dấu tool đang chạy và bật 'nhịp tim'; xóa log cũ nếu quá lớn."""
    global hb_thread, session_start
    try:
        if os.path.getsize(RUN_LOG) > 200_000:
            os.remove(RUN_LOG)
    except OSError:
        pass
    session_start = time.strftime("%d/%m %H:%M:%S")
    protect_termux()
    log("Bảo vệ Termux: phantom killer = " +
        (su("settings get global settings_enable_monitor_phantom_procs") or "không đọc được"))
    hb_stop.clear()
    hb_thread = threading.Thread(target=heartbeat, daemon=True)
    hb_thread.start()


def end_session():
    """Thoát bình thường: tắt nhịp tim rồi xóa file đánh dấu."""
    hb_stop.set()
    if hb_thread:
        hb_thread.join(3)
    try:
        os.remove(ALIVE)
    except OSError:
        pass


def main():
    if "--stop" in sys.argv:
        open(STOP, "w").close()
        print("Đã gửi lệnh dừng.")
        return
    if "--test" in sys.argv:
        test_screen()
        return
    lock = open(LOCK, "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit("Tool đang chạy rồi. Dừng bằng: python rejoin.py --stop")
    if "uid=0" not in su("id"):
        sys.exit("Không có quyền root. Hãy cấp root cho Termux.")
    if "--auto" not in sys.argv:
        offer_import_setup()
    threading.Thread(target=note_worker, daemon=True).start()
    actions = {"1": start, "2": choose_pkg, "3": choose_place, "4": set_cookie, "5": save_script,
               "7": setup_discord, "8": cam_menu, "9": install_apk, "10": send_discord,
               "11": setup_code_menu, "12": setup_webhook, "13": setup_reset}
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, on_signal)
    auto = "--auto" in sys.argv          # chạy rejoin ngay, không menu; dừng bằng: python rejoin.py --stop
    if auto:
        signal.signal(signal.SIGHUP, signal.SIG_IGN)     # đóng cửa sổ Termux không làm tool tắt theo
    start_bot()
    report_unclean_exit()
    start_session()
    fix_owner()
    updated, reason, trace = False, "Bạn chọn thoát (mục 6)", ""
    auto_ran = False
    try:
        while True:
            if auto:
                if auto_ran:
                    reason = "Chế độ --auto: rejoin đã dừng"
                    break
                auto_ran, choice = True, "1"
            else:
                show_menu()
                choice = ask_menu(f"{Y}{B}Chọn số [1-13, u]:{X}").strip().lower()
            if choice == "6":
                break
            if choice in ("u", "eu"):
                if update_exit():
                    updated, reason = True, "Thoát để cập nhật (phím u), đã xóa file cũ"
                    break
                time.sleep(2)
                continue
            if choice in actions:
                before = load_discord()
                try:
                    actions[choice]()
                except (KeyboardInterrupt, EOFError):
                    raise
                except Exception as e:
                    crash(e)
                if choice in ("7", "11") and load_discord() != before:
                    start_bot()                     # token/kênh mới: bật bot ngay để nhận !batdau
                elif bot and choice in ("2", "3", "4"):
                    bot.cfg = build_cfg()           # báo cáo dùng đúng bản/place/cookie mới
                if choice not in ("9", "10", "11", "12"):
                    time.sleep(2)
    except KeyboardInterrupt:
        print()
        reason = "Bấm Ctrl+C"
    except EOFError:
        print()
        reason = "Mất đầu vào bàn phím (cửa sổ Termux bị đóng?)"
    except Terminated as e:
        print()
        reason = f"Bị hệ thống tắt (tín hiệu {e}): Android đóng Termux hoặc phiên bị đóng"
    except Exception as e:
        reason, trace = f"Lỗi không xử lý được: {type(e).__name__}: {e}", traceback.format_exc()
        print(trace)
    finally:
        signal.signal(signal.SIGTERM, signal.SIG_IGN)   # đang gửi báo cáo thì đừng bị ngắt nữa
        signal.signal(signal.SIGHUP, signal.SIG_IGN)
        log(f"Thoát tool: {reason}")
        stop_bot(quiet=True)
        exit_report(reason, trace)
        end_session()
        fix_owner()
        run_quiet("termux-wake-unlock", shell=True)
    if updated:
        print(CLEAR + "Đã xóa bản cũ. Tải rejoin.py mới về Download rồi dán lệnh cài để chạy.")
    else:
        print(CLEAR + "Tạm biệt!")


if __name__ == "__main__":
    main()
