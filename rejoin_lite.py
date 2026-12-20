#!/usr/bin/env python3
"""Tool Rejoin 1.10.1 (Lite) - chạy trong Termux, cần root.

Chỉ giữ chức năng cốt lõi (mục 1-5). Chạy: python rejoin_lite.py
"""
import fcntl
import getpass
import json
import os
import queue
import random
import re
import select
import shlex
import shutil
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
from urllib.parse import parse_qs
from urllib.parse import urlparse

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


last_note = None


note_queue = queue.Queue()


note_done = threading.Event()


use_termux_api = True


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
    run_quiet(["su", "-lp", "2000", "-c", post], capture_output=True)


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
    kw.setdefault("stdin", subprocess.DEVNULL)
    kw.setdefault("capture_output", True)
    return subprocess.run(cmd, **kw)


def su(cmd):
    r = run_quiet(["su", "-c", cmd], capture_output=True, text=True, errors="ignore")
    return r.stdout.strip()


VERSION = "1.10.1"


def log(msg):
    print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)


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
        ["su", "-c", "logcat -v brief -T 1"], stdin=subprocess.DEVNULL,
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
    global roblox_pids, termux_since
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
    start = time.time()
    while time.time() - start < LOAD_WAIT:
        sleep(3)
        roblox_pids = get_pids(cfg["pkg"])
        if joined.is_set() or disconnected.is_set():
            return
        notify("🔄 Đang vào game...")


def run(cfg):
    global roblox_pids, tries
    su("logcat -c")
    threading.Thread(target=watch_logcat, daemon=True).start()
    join(cfg)
    if cfg.get("account"):
        cfg["account"].reset()
    while True:
        roblox_pids = get_pids(cfg["pkg"])
        reason = None
        if not roblox_pids:
            reason = "Roblox đã thoát / bị văng"
        elif disconnected.is_set():
            reason = "Bị kick hoặc mất kết nối"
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
            su(f"am force-stop {cfg['pkg']}")  # thoát hẳn game ngay
            log("Đã tắt Roblox.")
            left = random.randint(*REJOIN_DELAY)
            while left > 0:
                notify(f"⚠️ {reason}. Vào lại sau {left}s")
                step = min(5, left)
                sleep(step)
                left -= step
            while run_quiet(["su", "-c", "ping -c 1 -W 3 8.8.8.8"],
                                 capture_output=True).returncode != 0:
                notify("📵 Chưa có mạng, đang chờ...")
                sleep(10)
            tries += 1
            join(cfg)
            if cfg.get("account"):
                cfg["account"].reset()
            continue

        if joined.is_set():
            notify("✅ Đã vào game")
        else:
            notify("❔ Roblox đang mở (chưa xác nhận đã vào game)")
        until = time.time() + CHECK_EVERY
        while time.time() < until:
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
    print(f"\n{M}{B}Version : {VERSION} (Lite){X}\n{line}")
    items = [("1", "🚀", "Start Rejoin"), ("2", "🎮", "Chọn VNG / Quốc tế"),
             ("3", "📍", "Chọn Place"), ("4", "🍪", "Nhập Cookie"),
             ("5", "📜", "Nhập Script"), ("6", "❌", "Exit")]
    for number, icon, text in items:
        print(f"  {C}{number}){X} {icon} {Y}{text}{X}")
    print(line)
    print(f" Bản    : {G}{'VNG' if s['pkg'] == PKG_VNG else 'Quốc tế'}{X}")
    print(f" Place  : {G}{place}{X}")
    print(f" Cookie : {G}{'Đã lưu' if os.path.exists(COOKIE_FILE) else 'Chưa có'}{X}")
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


def crash(e):
    """Lỗi bất ngờ trong một mục: ghi chi tiết vào ~/.rejoin.log rồi quay về menu thay vì thoát."""
    import traceback
    try:
        with open(os.path.expanduser("~/.rejoin.log"), "a", encoding="utf-8") as f:
            f.write(f"[{time.strftime('%d/%m %H:%M:%S')}]\n{traceback.format_exc()}\n")
    except OSError:
        pass
    print(f"\n⚠️ Lỗi: {type(e).__name__}: {e}")
    print("Chi tiết lưu trong ~/.rejoin.log (gửi file này cho mình nếu lỗi lặp lại).")
    try:
        input("Nhấn Enter để về menu: ")
    except EOFError:
        pass


def watch_keyboard(end):
    while not end.is_set():
        if select.select([sys.stdin], [], [], 0.5)[0]:
            line = sys.stdin.readline()
            if not line:
                return
            if line.strip().lower() == "q":
                open(STOP, "w").close()
                return


def keep_awake():
    run_quiet("termux-wake-lock", shell=True)
    su("dumpsys deviceidle whitelist +com.termux")


def start():
    global tries, last_note
    cfg = load_settings()
    if not su(f"pm path {cfg['pkg']}"):
        print("Máy chưa cài bản Roblox này. Đổi ở mục 2.")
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
    try:
        run(cfg)
    except (Stop, KeyboardInterrupt):
        pass
    finally:
        su("pkill -f 'logcat -v brie[f]'")
        su(f"am force-stop {cfg['pkg']}")
        notify("⏹️ Đã dừng", ongoing=False)
        note_done.wait(20)
        run_quiet("termux-wake-unlock", shell=True)
        end.set()
        keyboard.join(2)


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
        sys.exit("Tool đang chạy rồi. Dừng bằng: python rejoin_lite.py --stop")
    if "uid=0" not in su("id"):
        sys.exit("Không có quyền root. Hãy cấp root cho Termux.")
    threading.Thread(target=note_worker, daemon=True).start()
    actions = {"1": start, "2": choose_pkg, "3": choose_place, "4": set_cookie, "5": save_script}
    try:
        while True:
            show_menu()
            choice = input(f"{Y}{B}Chọn số [1-6]: {X}").strip()
            if choice == "6":
                break
            if choice in actions:
                try:
                    actions[choice]()
                except (KeyboardInterrupt, EOFError):
                    raise
                except Exception as e:
                    crash(e)
                time.sleep(2)
    except (KeyboardInterrupt, EOFError):
        print()
    finally:
        run_quiet("termux-wake-unlock", shell=True)
    print(CLEAR + "Tạm biệt!")


if __name__ == "__main__":
    main()
