#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# Sing-box-yg 扩展代理程序 (sbagent)
#   1. 连接日志解析：源IP、协议、访问目标、出站、失败/探测记录
#   2. 防泄露参数重置：UUID/Vmess路径、Reality密钥、端口、订阅路径
#   3. 加密管理API：供 sing-box-yg-worker (Cloudflare Worker) 多服务器Web面板调用
# 仅依赖 python3 标准库 + openssl 命令，兼容 Python 3.6+
import argparse
import base64
import collections
import ctypes
import ctypes.util
import datetime
import errno
import functools
import gzip
import hashlib
import heapq
import hmac
import io
import ipaddress
import itertools
import json
import math
import os
import re
import secrets
import shlex
import shutil
import socket
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from urllib.parse import parse_qs, quote, urlsplit
import uuid as uuidlib
import zlib
from http.server import BaseHTTPRequestHandler, HTTPServer

try:
    import sqlite3
except ImportError:  # 极少数精简系统的 python3 不带 sqlite3，流量统计不可用
    sqlite3 = None

VERSION = "1.5.7"
START_TS = time.time()  # 进程启动时间：重启后拒绝启动前签发的请求（内存中的 nonce 表已清空，防止重放）
UPDATE_BASE = os.environ.get("SB_UPDATE_BASE", "https://raw.githubusercontent.com/yixuexiaoao/sing-box-yg/main")
SB_SCRIPT = os.environ.get("SB_SCRIPT", "/usr/bin/sb")
SB_DIR = os.environ.get("SB_DIR", "/etc/s-box")
SB_BIN = os.environ.get("SB_BIN", os.path.join(SB_DIR, "sing-box"))
SB_CMD = os.environ.get("SB_CMD", "/usr/bin/sb")
WEB_DIR = os.environ.get("SB_WEBDIR", "/root/websbox")
LOG_FILE = os.path.join(SB_DIR, "sing-box.log")
API_CONF = os.path.join(SB_DIR, "sbapi.json")
LEAK_CONF = os.path.join(SB_DIR, "sbleak.json")
RESET_LOG = os.path.join(SB_DIR, "sbreset.log")
LOG_POLICY_CONF = os.path.join(SB_DIR, "sblog.json")
CLASH_CONF = os.path.join(SB_DIR, "sbclash.json")
TRAFFIC_DB = os.path.join(SB_DIR, "sbtraffic.db")
API_LOG = os.path.join(SB_DIR, "sbapi.log")
CONF_NAMES = ("sb10.json", "sb11.json", "sb.json")
LOG_MAX_MB = 10
# 旧纯 shell 行和新版兼容行都含有这个标记，关闭日志时可一并清除。
ROTATE_MARK = "sing-box.log; [ -f $f ]"
ROTATE_FALLBACK = ("f=%s; [ -f $f ] && [ $(wc -c < $f) -gt %d ] && cp -f $f $f.1 && : > $f"
                   % (LOG_FILE, LOG_MAX_MB * 1024 * 1024))
LEGACY_ROTATE_CRON = "*/10 * * * * " + ROTATE_FALLBACK
ROTATE_CRON = ("*/10 * * * * if command -v python3 >/dev/null 2>&1 && [ -s /etc/s-box/sbagent.py ]; "
               "then python3 /etc/s-box/sbagent.py rotate; else " + ROTATE_FALLBACK + "; fi")
PROTO_NAMES = {"vless": "Vless-reality", "vmess": "Vmess-ws", "hysteria2": "Hysteria2",
               "tuic": "Tuic5", "anytls": "Anytls"}


# ---------------------------------------------------------------- 工具函数
class ApiInputError(ValueError):
    """仅用于可公开的参数提示，禁止拼接请求原文。"""


class ApiOperationError(RuntimeError):
    """可进入 API 响应和审计日志的业务提示。"""


class StateLock(object):
    """同一进程可重入，并与其它 sbagent CLI/cron 进程互斥。"""
    def __init__(self):
        self.lock = threading.RLock()
        self.depth = 0
        self.file = None

    def __enter__(self):
        self.lock.acquire()
        try:
            if not self.depth:
                os.makedirs(SB_DIR, mode=0o700, exist_ok=True)
                self.file = open(os.path.join(SB_DIR, ".sbagent.lock"), "a+b")
                if os.name == "nt":
                    import msvcrt
                    if not os.path.getsize(self.file.name):
                        self.file.write(b"\0")
                        self.file.flush()
                    self.file.seek(0)
                    while True:
                        try:
                            msvcrt.locking(self.file.fileno(), msvcrt.LK_NBLCK, 1)
                            break
                        except OSError as e:
                            if e.errno not in (errno.EACCES, errno.EAGAIN, errno.EDEADLK):
                                raise
                            time.sleep(0.05)
                else:
                    import fcntl
                    fcntl.flock(self.file.fileno(), fcntl.LOCK_EX)
            self.depth += 1
            return self
        except BaseException:
            if self.file is not None:
                self.file.close()
                self.file = None
            self.lock.release()
            raise

    def __exit__(self, *args):
        self.depth -= 1
        try:
            if not self.depth:
                self.file.close()  # 关闭句柄同时释放操作系统文件锁
                self.file = None
        finally:
            self.lock.release()


STATE_LOCK = StateLock()


def serialized(fn):
    @functools.wraps(fn)
    def locked(*args, **kwargs):
        with STATE_LOCK:
            return fn(*args, **kwargs)
    return locked


def run(cmd, timeout=60, data=None, shell=False):
    try:
        p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, shell=shell)
        out, _ = p.communicate(data, timeout=timeout)
        return p.returncode, out
    except subprocess.TimeoutExpired:
        p.kill()
        p.wait()
        return 124, b"timeout"
    except OSError as e:
        return 127, str(e).encode()


def runs(cmd, timeout=60, shell=False):
    rc, out = run(cmd, timeout=timeout, shell=shell)
    return rc, out.decode("utf-8", "replace").strip()


def has(cmd):
    return shutil.which(cmd) is not None


def read(path, default=""):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return default


def write(path, text, mode=None):
    fd, tmp = tempfile.mkstemp(prefix="." + os.path.basename(path) + ".", dir=os.path.dirname(path) or ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        if mode is not None:
            os.chmod(tmp, mode)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def load_json(path, default=None):
    try:
        return json.loads(read(path))
    except ValueError:
        return default


JSON_STRING = r'"(?:[^"\\]|\\.)*"'
JSON_COMMENTS = re.compile(JSON_STRING + r"|//[^\r\n]*|/\*[\s\S]*?\*/")
JSON_TRAILING_COMMA = re.compile(JSON_STRING + r"|,(?=[ \t\r\n]*[}\]])")
JSON_SPACE = re.compile(r"[ \t\r\n]*")
JSON_DECODER = json.JSONDecoder()


def mask_json_comments(text):
    return JSON_COMMENTS.sub(lambda m: m[0] if m[0][0] == '"' else re.sub(r"[^\r\n]", " ", m[0]), text)


def mask_trailing_commas(text):
    return JSON_TRAILING_COMMA.sub(lambda m: " " if m[0] == "," else m[0], text)


def load_sbjson():
    text = read(os.path.join(SB_DIR, "sb.json"))
    try:
        cfg = json.loads(mask_trailing_commas(mask_json_comments(text)))
    except ValueError:
        return {}
    return cfg if isinstance(cfg, dict) else {}


def is_alpine():
    return has("apk")


def svc_active(name):
    if is_alpine():
        return "started" in runs(["rc-service", name, "status"])[1]
    return runs(["systemctl", "is-active", name])[1] == "active"


def svc_restart(name):
    if is_alpine():
        return runs(["rc-service", name, "restart"], timeout=60)
    runs(["systemctl", "enable", name])
    return runs(["systemctl", "restart", name], timeout=60)


def fmt_ts(ts):
    if not ts:
        return ""
    return datetime.datetime.fromtimestamp(ts).strftime("%Y-%m-%d %H:%M:%S")


def split_hostport(s):
    s = (s or "").strip()
    if not s:
        return "", ""
    if s.startswith("["):
        i = s.find("]")
        host, rest = s[1:i], s[i + 1:]
        return host, rest[1:] if rest.startswith(":") else ""
    if s.count(":") == 1:
        host, port = s.split(":")
        return host, port
    if s.count(":") > 1:  # 无方括号的IPv6
        host, _, port = s.rpartition(":")
        if port.isdigit() and ":" in host:
            return host, port
        return s, ""
    return s, ""


def norm_ip(ip):
    if ip.lower().startswith("::ffff:") and "." in ip:
        return ip[7:]
    return ip


def is_local_ip(ip):
    return ip in ("127.0.0.1", "::1", "localhost") or ip.startswith("127.")


# ---------------------------------------------------------------- 日志解析
ANSI_RE = re.compile(r"\x1b\[[0-9;]*m")
LINE_RE = re.compile(r"^(?:([+-]\d{4}) )?(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}) "
                     r"(TRACE|DEBUG|INFO|WARN|ERROR|FATAL|PANIC) (?:\[(\d+) [^\]]*\] )?(.*)$")
TAG_RE = re.compile(r"^((?:inbound|outbound|endpoint)/([\w-]+)\[([^\]]*)\]|[\w-]+): (.*)$")
FROM_RE = re.compile(r"^inbound (packet )?connection from (\S+)$")
TO_RE = re.compile(r"^(?:\[([^\]]*)\] )?inbound (packet )?connection to (\S+)$")
OUT_RE = re.compile(r"^outbound (packet )?connection to (\S+)$")
SNIFF_RE = re.compile(r"^sniffed (packet )?protocol: ([\w-]+)(?:, domain: ([^,\s]+))?")
ERRFROM_RE = re.compile(r"from ((?:\[[0-9a-fA-F:.]+\]|[0-9a-fA-F:.]+):\d+)")


def parse_time(tz, ts):
    try:
        if tz:
            return datetime.datetime.strptime(tz + " " + ts, "%z %Y-%m-%d %H:%M:%S").timestamp()
        return time.mktime(time.strptime(ts, "%Y-%m-%d %H:%M:%S"))
    except ValueError:
        return 0


LOG_BUDGET = 40 * 1024 * 1024
MAX_RECS = 200000
INDEX_IDLE = 600


def _file_id(path):
    try:
        st = os.stat(path)
        return st.st_dev, st.st_ino, st.st_size, st.st_mtime
    except OSError:
        return None


def log_archives():
    """归档日志，按新→旧：sing-box.log.1（未压缩）、sing-box.log.1.gz、.2.gz ..."""
    out = [LOG_FILE + ".1"] if os.path.exists(LOG_FILE + ".1") else []
    i = 1
    while os.path.exists("%s.%d.gz" % (LOG_FILE, i)):
        out.append("%s.%d.gz" % (LOG_FILE, i))
        i += 1
    return out


def _read_file(path):
    if path.endswith(".gz"):
        with gzip.open(path, "rb") as f:
            return f.read()
    with open(path, "rb") as f:
        return f.read()


def _log_tail(path, limit):
    if path.endswith(".gz"):
        # gzip 没有随机访问索引，逐块读取并只保留尾部所需的字节。
        chunks = collections.deque()
        size = 0
        dropped = False
        with gzip.open(path, "rb") as f:
            for data in iter(lambda: f.read(min(65536, limit)), b""):
                chunks.append(data)
                size += len(data)
                while size - len(chunks[0]) >= limit:
                    size -= len(chunks.popleft())
                    dropped = True
        data = b"".join(chunks)
        start = max(0, size - limit)
        # 若曾移除整块，已经离开文件开头，即使余量正好等于 limit。
        clipped = start > 0 or dropped
        data = data[start:]
    else:
        with open(path, "rb") as f:
            start = max(0, os.fstat(f.fileno()).st_size - limit)
            f.seek(start)
            data = f.read(limit)
        clipped = start > 0
    if clipped:
        first = data.find(b"\n")
        return data[first + 1:] if first >= 0 else b""
    return data


def read_log_data(max_bytes=LOG_BUDGET):
    """读取当前日志与归档（含 .gz）的尾部，返回 (按时间顺序的文本块列表, 当前文件已读到的完整行位置)。"""
    chunks = []
    pos = 0
    budget = max_bytes
    if os.path.exists(LOG_FILE):
        with open(LOG_FILE, "rb") as f:
            size = os.fstat(f.fileno()).st_size
            start = max(0, size - budget)
            f.seek(start)
            data = f.read(size - start)
        if start:
            data = data[data.find(b"\n") + 1:]
        cut = data.rfind(b"\n") + 1  # 只取完整行，未写完的行留给下次增量读取
        pos = size - (len(data) - cut)
        data = data[:cut]
        budget -= len(data)
        chunks.insert(0, data)
    for path in log_archives():
        if budget <= 0:
            break
        try:
            data = _log_tail(path, budget)
        except (OSError, EOFError, zlib.error):
            continue
        budget -= len(data)
        chunks.insert(0, data)
    return chunks, pos


def read_log_lines(max_bytes=LOG_BUDGET):
    for data in read_log_data(max_bytes)[0]:
        for line in data.decode("utf-8", "replace").splitlines():
            yield line


class LogParser(object):
    """把 sing-box 日志按连接ID关联为访问记录（时间正序），支持增量喂入。"""

    def __init__(self):
        self.recs = []
        self.conns = collections.OrderedDict()  # 连接ID -> {src, sport, proto, tag, cur}
        self._tkey = None
        self._tval = 0

    def _state(self, cid):
        st = self.conns.get(cid)
        if st is None:
            st = self.conns[cid] = {}
            if len(self.conns) > 100000:
                self.conns.popitem(last=False)
        return st

    def _time(self, tz, tstr):
        if (tz, tstr) != self._tkey:  # 同一秒内大量日志，缓存避免重复 strptime
            self._tkey = (tz, tstr)
            self._tval = parse_time(tz, tstr)
        return self._tval

    def feed(self, lines):
        recs, conns, state = self.recs, self.conns, self._state
        for raw in lines:
            # 先用子串快速排除 DNS、启动等无关行，避免逐行正则
            if "connection" not in raw and "sniffed" not in raw and "ERROR" not in raw and "WARN" not in raw:
                continue
            if "\x1b" in raw:
                raw = ANSI_RE.sub("", raw)
            m = LINE_RE.match(raw.rstrip("\r\n"))
            if not m:
                continue
            tz, tstr, level, cid, rest = m.groups()
            tm = TAG_RE.match(rest)
            if tm:
                _, ptype, ptag, msg = tm.groups()
            else:
                ptype, ptag, msg = None, None, rest
            if level in ("INFO", "DEBUG", "TRACE"):
                if not cid:
                    continue
                if msg.startswith("inbound "):
                    fm = FROM_RE.match(msg)
                    if fm:
                        host, port = split_hostport(fm.group(2))
                        conns.pop(cid, None)
                        state(cid).update(src=norm_ip(host), sport=port, proto=ptype, tag=ptag)
                        continue
                tom = TO_RE.match(msg)
                if tom:
                    st = state(cid)
                    rec = {"t": self._time(tz, tstr), "id": cid, "proto": ptype or st.get("proto"),
                           "tag": ptag or st.get("tag"), "src": st.get("src", ""), "sport": st.get("sport", ""),
                           "dst": tom.group(3), "net": "udp" if tom.group(2) else "tcp"}
                    if tom.group(1) and not tom.group(1).isdigit():
                        rec["user"] = tom.group(1)
                    recs.append(rec)
                    st["cur"] = rec
                    continue
                om = OUT_RE.match(msg)
                if om:
                    cur = conns.get(cid, {}).get("cur")
                    if cur is not None and "out" not in cur:
                        cur["out"] = "%s[%s]" % (ptype, ptag) if ptype else ""
                        if om.group(2) != cur["dst"]:
                            cur["odst"] = om.group(2)
                    continue
                sm = SNIFF_RE.match(msg)
                if sm:
                    cur = conns.get(cid, {}).get("cur")
                    if cur is not None:
                        cur["sniff"] = sm.group(2)
                        if sm.group(3):
                            cur["domain"] = sm.group(3)
                continue
            # WARN / ERROR：认证失败、主动探测、连接异常
            st = conns.get(cid) if cid else None
            cur = st.get("cur") if st else None
            if cur is not None:
                cur.setdefault("err", msg[:300])
                continue
            src, sport = (st.get("src"), st.get("sport")) if st else ("", "")
            if not src:
                em = ERRFROM_RE.search(msg)
                if not em:
                    continue
                host, sport = split_hostport(em.group(1))
                src = norm_ip(host)
            rec = {"t": self._time(tz, tstr), "id": cid or "", "proto": ptype or (st or {}).get("proto"),
                   "tag": ptag or (st or {}).get("tag"), "src": src, "sport": sport, "dst": "",
                   "net": "tcp", "err": msg[:300]}
            recs.append(rec)
            if st is not None:
                st["cur"] = rec
        if len(recs) > MAX_RECS:
            del recs[:len(recs) - MAX_RECS]
        return self


def parse_log(lines):
    return LogParser().feed(lines).recs


class LogIndex(object):
    """API 常驻模式下的日志缓存：只增量解析新追加的内容；轮转/截断时重建；空闲后释放内存。"""

    def __init__(self):
        self.lock = threading.Lock()
        self.parser = None
        self.ident = None
        self.rot = None
        self.pos = 0
        self.used = 0

    def records(self):
        with self.lock:
            self.used = time.time()
            cur = _file_id(LOG_FILE)
            rot = tuple(_file_id(p) for p in log_archives())
            ident = cur[:2] if cur else None
            delta = cur[2] - self.pos if cur else 0
            if self.parser is None or ident != self.ident or rot != self.rot or delta < 0 or delta > LOG_BUDGET:
                chunks, self.pos = read_log_data(LOG_BUDGET)
                self.parser = LogParser()
                for data in chunks:
                    self.parser.feed(data.decode("utf-8", "replace").splitlines())
                self.ident, self.rot = ident, rot
            elif cur and cur[2] > self.pos:
                with open(LOG_FILE, "rb") as f:
                    f.seek(self.pos)
                    data = f.read(delta)
                cut = data.rfind(b"\n") + 1
                if cut:
                    self.parser.feed(data[:cut].decode("utf-8", "replace").splitlines())
                    self.pos += cut
            return list(self.parser.recs)

    def drop_if_idle(self):
        with self.lock:
            if self.parser is not None and time.time() - self.used > INDEX_IDLE:
                self.parser = None


LOG_INDEX = None  # serve 模式下启用


def all_records():
    if LOG_INDEX is not None:
        return LOG_INDEX.records()
    return parse_log(read_log_lines())


def rec_target(r):
    return r.get("domain") or r.get("dst") or ""


def rec_host(r):
    return split_hostport(rec_target(r))[0]


def _first_since(recs, since):
    """记录按时间追加（基本有序），二分找到第一条 t >= since 的位置，避免逐条扫描整个时间窗之外的记录。"""
    lo, hi = 0, len(recs)
    while lo < hi:
        mid = (lo + hi) // 2
        if recs[mid]["t"] < since:
            lo = mid + 1
        else:
            hi = mid
    return lo


def filter_recs(recs, hours=None, ip=None, q=None, proto=None, only_err=False, hide_local=False, ip_exact=None,
                tail_limit=None):
    since = time.time() - float(hours) * 3600 if hours else 0
    q = (q or "").lower()
    out = []
    start = _first_since(recs, since) if since else 0
    if not (ip or ip_exact or proto or only_err or hide_local or q):
        if tail_limit is not None:
            return recs[max(start, len(recs) - tail_limit):][::-1]
        return recs[start:]
    candidates = (recs[start:] if tail_limit is None else
                  itertools.islice(reversed(recs), len(recs) - start))
    for r in candidates:
        if since and r["t"] < since:
            continue
        if ip and ip not in r["src"]:
            continue
        if ip_exact and r["src"] != ip_exact:
            continue
        if proto and r.get("proto") != proto:
            continue
        if only_err and not r.get("err"):
            continue
        if hide_local and is_local_ip(r["src"]):
            continue
        if q:
            hay = " ".join(str(r.get(k, "")) for k in ("dst", "domain", "odst", "out", "err", "user")).lower()
            if q not in hay:
                continue
        out.append(r)
        if tail_limit is not None and len(out) >= tail_limit:
            break
    return out


def log_info():
    size = os.path.getsize(LOG_FILE) if os.path.exists(LOG_FILE) else 0
    archives = log_archives()
    asize = sum(os.path.getsize(a) for a in archives)
    return {"enabled": logging_enabled(), "file": LOG_FILE, "size": size + asize, "current": size,
            "archives": len(archives), "archive_size": asize, "policy": log_policy()}


def query_logs(p):
    recs = all_records()
    limit = max(1, min(int(p.get("limit") or 200), 5000))
    sel = filter_recs(recs, p.get("hours"), p.get("ip"), p.get("q"), p.get("proto"),
                      bool(p.get("err")), bool(p.get("hidelocal")), p.get("ipx"), tail_limit=limit)
    sel = [dict(r, time=fmt_ts(r["t"])) for r in sel]  # 复制：缓存的记录被多个请求线程共享，不能就地修改
    info = log_info()
    info.update(records=sel, matched=len(sel), total=len(recs),
                first=fmt_ts(recs[0]["t"]) if recs else "", last=fmt_ts(recs[-1]["t"]) if recs else "")
    return info


def query_stats(p):
    hours = p.get("hours", 24)
    top = max(1, min(int(p.get("top") or 100), 1000))
    recs = filter_recs(all_records(), hours)
    by_ip = {}
    by_dest = {}
    hosts = {}  # 目标 -> 主机名：同一目标大量重复，缓存避免逐条拆分 host:port
    errors = 0
    for r in recs:
        s = by_ip.get(r["src"])
        if s is None:
            s = by_ip[r["src"]] = {"ip": r["src"], "count": 0, "err": 0, "first": r["t"], "last": r["t"],
                                   "protos": set(), "dests": collections.Counter()}
        s["count"] += 1
        s["last"] = r["t"]
        if r.get("proto"):
            s["protos"].add(r["proto"])
        if r.get("err"):
            s["err"] += 1
            errors += 1
        tgt = r.get("domain") or r.get("dst") or ""
        host = hosts.get(tgt)
        if host is None:
            host = hosts[tgt] = split_hostport(tgt)[0]
        if host:
            s["dests"][host] += 1
            d = by_dest.get(host)
            if d is None:
                d = by_dest[host] = {"host": host, "count": 0, "ips": set(), "last": r["t"]}
            d["count"] += 1
            d["ips"].add(r["src"])
            d["last"] = r["t"]
    ips = heapq.nlargest(top, by_ip.values(), key=lambda x: x["count"])
    dests = heapq.nlargest(top, by_dest.values(), key=lambda x: x["count"])
    return {
        "hours": hours,
        "conns": len(recs),
        "errors": errors,
        "unique_ips": len([i for i in by_ip if i and not is_local_ip(i)]),
        "unique_dests": len(by_dest),
        "ips": [{"ip": s["ip"], "count": s["count"], "err": s["err"], "first": fmt_ts(s["first"]),
                 "last": fmt_ts(s["last"]), "protos": sorted(s["protos"]), "local": is_local_ip(s["ip"]),
                 "top": [[h, c] for h, c in s["dests"].most_common(8)]} for s in ips[:top]],
        "dests": [{"host": d["host"], "count": d["count"], "ips": len(d["ips"]),
                   "last": fmt_ts(d["last"])} for d in dests[:top]],
    }


def inbound_ports():
    res = {}
    for ib in load_sbjson().get("inbounds", []):
        if "listen_port" in ib:
            res[int(ib["listen_port"])] = ib.get("type", "")
    return res


def query_peers(_p=None):
    """当前在线的客户端IP：TCP取自 ss，UDP(Hy2/Tuic) 取自 conntrack。"""
    ports = inbound_ports()
    peers = collections.Counter()
    proto_of = {}
    if has("ss"):
        _, out = runs(["ss", "-tn", "state", "established"])
        for line in out.splitlines():
            f = line.split()
            if len(f) < 4 or not f[0].isdigit():
                continue
            lh, lp = split_hostport(f[2])
            ph, _ = split_hostport(f[3])
            if lp.isdigit() and int(lp) in ports:
                ip = norm_ip(ph)
                peers[ip] += 1
                proto_of[ip] = ports[int(lp)]
    ct = read("/proc/net/nf_conntrack")
    for line in ct.splitlines():
        if " udp " not in " " + line + " ":
            continue
        kv = re.findall(r"(src|dst|sport|dport)=(\S+)", line)
        if len(kv) < 8:
            continue
        reply = dict(kv[4:8])  # 回包方向：src=服务器 sport=监听端口 dst=客户端
        sp = reply.get("sport", "")
        if sp.isdigit() and int(sp) in ports:
            ip = norm_ip(reply.get("dst", ""))
            peers[ip] += 1
            proto_of[ip] = ports[int(sp)]
    return {"peers": [{"ip": ip, "conns": n, "proto": proto_of.get(ip, ""), "local": is_local_ip(ip)}
                      for ip, n in peers.most_common()]}


# ---------------------------------------------------------------- 日志开关与轮转
def conf_paths():
    return [os.path.join(SB_DIR, n) for n in CONF_NAMES if os.path.exists(os.path.join(SB_DIR, n))]


def logging_enabled():
    return load_sbjson().get("log", {}).get("output") == LOG_FILE


@serialized
def set_logging(on):
    # 只改 "timestamp": true 这一行，保持 sb.sh 依赖的行号不变
    out_kv = ', "output": %s' % json.dumps(LOG_FILE)
    changed = False
    for path in conf_paths():
        text = read(path)
        new = re.sub(r'("timestamp":\s*true)(, "output": "(?:[^"\\]|\\.)*")?',
                     lambda m: m.group(1) + (out_kv if on else ""), text, count=1)
        if new != text:
            write(path, new)
            changed = True
    if on:
        cron_set(ROTATE_MARK, ROTATE_CRON)
    else:
        cron_del(ROTATE_MARK)
    if changed:
        svc_restart("sing-box")
    return {"enabled": logging_enabled()}


LOG_POLICY_DEFAULT = {"max_mb": LOG_MAX_MB, "keep": 5, "compress": True, "retain_days": 30}


@serialized
def log_policy(p=None):
    """日志策略：单文件上限(MB)、保留归档份数、归档是否 gzip 压缩、归档保留天数(0=不限)。"""
    pol = dict(LOG_POLICY_DEFAULT)
    pol.update(load_json(LOG_POLICY_CONF, None) or {})
    if p:
        for k in LOG_POLICY_DEFAULT:
            if k in p and p[k] is not None:
                pol[k] = p[k]
        pol["max_mb"] = float(pol["max_mb"])
        pol["keep"] = int(pol["keep"])
        pol["compress"] = bool(pol["compress"]) if not isinstance(pol["compress"], str) else pol["compress"] in ("1", "true")
        pol["retain_days"] = int(pol["retain_days"])
        if not (1 <= pol["max_mb"] <= 500 and 0 <= pol["keep"] <= 100 and 0 <= pol["retain_days"] <= 3650):
            raise ApiInputError("单文件上限需 1~500MB，归档份数 0~100，保留天数 0~3650")
        if pol["max_mb"] * (pol["keep"] + 1) > 2048:
            raise ApiInputError("日志总量（单文件上限 ×（归档份数+1））不能超过 2048MB，防止占满磁盘")
        write(LOG_POLICY_CONF, json.dumps(pol))
        rotate()
    return pol


def _archive_pending(pol):
    """把未压缩的 sing-box.log.1 转为 .1.gz，原有 .N.gz 依次后移。"""
    plain = LOG_FILE + ".1"
    if not pol["compress"] or not os.path.exists(plain):
        return
    olds = log_archives()[1:] if log_archives()[:1] == [plain] else log_archives()
    for i in range(len(olds), 0, -1):
        os.replace("%s.%d.gz" % (LOG_FILE, i), "%s.%d.gz" % (LOG_FILE, i + 1))
    with open(plain, "rb") as src, gzip.open(LOG_FILE + ".1.gz.tmp", "wb", 6) as dst:
        shutil.copyfileobj(src, dst)
    os.replace(LOG_FILE + ".1.gz.tmp", LOG_FILE + ".1.gz")
    os.remove(plain)


def _enforce_archives(pol):
    removed = 0
    cutoff = time.time() - pol["retain_days"] * 86400 if pol["retain_days"] else 0
    for i, path in enumerate(a for a in log_archives() if a.endswith(".gz")):
        if i >= pol["keep"] or (cutoff and os.path.getmtime(path) < cutoff):
            os.remove(path)
            removed += 1
    return removed


@serialized
def rotate(max_mb=None):
    pol = log_policy()
    limit = (max_mb or pol["max_mb"]) * 1024 * 1024
    rotated = False
    if os.path.exists(LOG_FILE) and os.path.getsize(LOG_FILE) >= limit:
        _archive_pending(pol)  # 先归档上一份，避免被覆盖
        shutil.copyfile(LOG_FILE, LOG_FILE + ".1")
        with open(LOG_FILE, "r+b") as f:  # sing-box 以 O_APPEND 写入，原地截断安全
            f.truncate(0)
        rotated = True
    _archive_pending(pol)
    return {"rotated": rotated, "removed": _enforce_archives(pol)}


@serialized
def clear_log():
    if os.path.exists(LOG_FILE):
        with open(LOG_FILE, "r+b") as f:
            f.truncate(0)
    for path in log_archives():
        os.remove(path)
    return {"cleared": True}


LINE_TS_RE = re.compile(rb"^(?:[+-]\d{4} )?(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)")


def parse_when(v, default=None):
    """时间参数：秒级时间戳，或服务器本地时间 'YYYY-MM-DD' / 'YYYY-MM-DD HH:MM[:SS]'。"""
    if v in (None, ""):
        return default
    if isinstance(v, (int, float)) or re.match(r"^\d{9,11}(\.\d+)?$", str(v)):
        return float(v)
    s = str(v).strip().replace("T", " ")
    for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M", "%Y-%m-%d"):
        try:
            return time.mktime(time.strptime(s, fmt))
        except ValueError:
            pass
    raise ApiInputError("时间格式错误（应为 YYYY-MM-DD 或 YYYY-MM-DD HH:MM）")


@serialized
def prune_log(p):
    """删除 [start, end) 时间段内的日志行（按服务器本地时间），涉及当前日志与全部归档。"""
    start = parse_when(p.get("start"), 0)
    end = parse_when(p.get("end"))
    if p.get("days") not in (None, ""):
        end = time.time() - float(p["days"]) * 86400
    if end is None:
        raise ApiInputError("请指定结束时间 end 或保留天数 days")
    lo = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(start)).encode()
    hi = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(end)).encode()
    removed = files = 0
    for path in [LOG_FILE] + log_archives():
        try:
            data = _read_file(path)
        except (OSError, EOFError, zlib.error):
            continue
        keep, drop = [], 0
        for line in data.splitlines(True):
            m = LINE_TS_RE.match(line)
            if m and lo <= m.group(1) < hi:
                drop += 1
            else:
                keep.append(line)
        if not drop:
            continue
        removed += drop
        files += 1
        out = b"".join(keep)
        if path == LOG_FILE:
            with open(path, "r+b") as f:
                f.seek(0)
                f.write(out)
                f.truncate()
        elif not out:
            os.remove(path)
        elif path.endswith(".gz"):
            with gzip.open(path + ".tmp", "wb", 6) as f:
                f.write(out)
            os.replace(path + ".tmp", path)
        else:
            with open(path, "wb") as f:
                f.write(out)
    return {"removed_lines": removed, "files": files, "range": [fmt_ts(start), fmt_ts(end)]}


def raw_log(p):
    n = max(1, min(int(p.get("lines") or 200), 5000))
    lines = collections.deque(read_log_lines(4 * 1024 * 1024), maxlen=n)
    return {"lines": [ANSI_RE.sub("", l) for l in lines]}


def cron_lines():
    rc, out = runs(["crontab", "-l"])
    return out.splitlines() if rc == 0 else []


def cron_write(lines):
    run(["crontab", "-"], data=("\n".join(lines) + "\n").encode())


@serialized
def migrate_rotation_cron():
    lines = cron_lines()
    if LEGACY_ROTATE_CRON in lines:
        cron_write([line for line in lines if line not in (LEGACY_ROTATE_CRON, ROTATE_CRON)] + [ROTATE_CRON])


@serialized
def cron_set(marker, line):
    lines = [l for l in cron_lines() if marker not in l]
    lines.append(line)
    cron_write(lines)


@serialized
def cron_del(marker):
    lines = cron_lines()
    keep = [l for l in lines if marker not in l]
    if keep != lines:
        cron_write(keep)


def cron_get(marker):
    for l in cron_lines():
        if marker in l:
            return l
    return ""


# ---------------------------------------------------------------- 节点链接
LINK_FILES = (("vless-reality", "vl_reality.txt"), ("vmess-ws", "vm_ws.txt"), ("vmess-ws-tls", "vm_ws_tls.txt"),
              ("vmess-argo临时", "vm_ws_argols.txt"), ("vmess-argo固定", "vm_ws_argogd.txt"),
              ("hysteria2", "hy2.txt"), ("tuic5", "tuic5.txt"), ("anytls", "an.txt"))


def read_subtoken():
    token = read(os.path.join(SB_DIR, "subtoken.log"))
    if token.endswith("\n"):
        token = token[:-1]
        if token.endswith("\r"):
            token = token[:-1]
    return token


def subscription_path(token):
    """订阅令牌只能指向网页根目录中的普通单段目录。"""
    if (not token or token in (".", "..") or "/" in token or "\\" in token or
            any(ord(char) < 32 or 127 <= ord(char) <= 159 for char in token)):
        raise ApiInputError("订阅路径异常，请先卸载并重新配置本地订阅")
    root = os.path.abspath(WEB_DIR)
    path = os.path.join(root, token)
    if (os.path.islink(root) or os.path.islink(path) or
            (os.path.lexists(root) and not os.path.isdir(root)) or
            os.path.dirname(os.path.realpath(path)) != os.path.realpath(root) or
            (os.path.lexists(path) and not os.path.isdir(path))):
        raise ApiInputError("订阅目录异常，请先卸载并重新配置本地订阅")
    return path


def get_links(_p=None):
    links = []
    for name, fn in LINK_FILES:
        v = read(os.path.join(SB_DIR, fn)).strip()
        if v:
            links.append({"name": name, "link": v})
    subs = []
    token = read_subtoken()
    port = read(os.path.join(SB_DIR, "subport.log")).strip()
    ip = read(os.path.join(SB_DIR, "server_ip.log")).strip()
    try:
        local_sub = subscription_path(token) if token else ""
    except ValueError:
        local_sub = ""
    if local_sub and port and os.path.isdir(local_sub):
        base = "http://%s:%s/%s" % (ip, port, quote(token, safe=""))
        subs += [{"name": "Clash/Mihomo订阅", "link": base + "/clmi.yaml"},
                 {"name": "Sing-box订阅", "link": base + "/sbox.json"},
                 {"name": "聚合节点订阅", "link": base + "/jhsub.txt"}]
    read_token = read(os.path.join(SB_DIR, "gitlabreadtoken.txt")).strip()
    push_token = read(os.path.join(SB_DIR, "gitlabtoken.txt")).strip()
    for name, fn in (("Gitlab Sing-box订阅", "sing_box_gitlab.txt"), ("Gitlab Mihomo订阅", "clash_meta_gitlab.txt"),
                     ("Gitlab 聚合订阅", "jh_sub_gitlab.txt")):
        v = read(os.path.join(SB_DIR, fn)).strip()
        if v and read_token and read_token != push_token:
            try:
                url = urlsplit(v)
                if url.scheme == "https" and url.netloc == "gitlab.com" and parse_qs(url.query).get("private_token") == [read_token]:
                    subs.append({"name": name, "link": v})
            except ValueError:
                pass
    return {"links": links, "subs": subs, "rev": params_rev()}


# ---------------------------------------------------------------- 防泄露参数重置
RESET_ITEMS = ("uuid", "path", "reality", "ports", "subtoken")


def parse_items(items):
    if isinstance(items, str):
        items = [i.strip() for i in items.split(",") if i.strip()]
    s = set(items)
    if "full" in s:
        s |= {"uuid", "path", "reality", "subtoken", "ports"}
    if "all" in s:
        s |= {"uuid", "path", "reality", "subtoken"}
    s &= set(RESET_ITEMS)
    if not s:
        raise ApiInputError("未指定重置项目：uuid,path,reality,ports,subtoken,all,full")
    return s


def port_in_use(port):
    for fam, typ in ((socket.AF_INET, socket.SOCK_STREAM), (socket.AF_INET, socket.SOCK_DGRAM)):
        s = socket.socket(fam, typ)
        try:
            s.bind(("0.0.0.0", port))
        except OSError:
            return True
        finally:
            s.close()
    return False


def free_port(exclude):
    for _ in range(500):
        p = 10000 + secrets.randbelow(55536)
        if p not in exclude and not port_in_use(p):
            return p
    raise ApiOperationError("找不到可用端口")


def gen_reality():
    rc, out = runs([SB_BIN, "generate", "reality-keypair"])
    priv = re.search(r"PrivateKey:\s*(\S+)", out)
    pub = re.search(r"PublicKey:\s*(\S+)", out)
    if rc != 0 or not priv or not pub:
        raise ApiOperationError("生成Reality密钥失败")
    return priv.group(1).strip('"'), pub.group(1).strip('"')


def iptables_retarget(old, new):
    """端口跳跃的 DNAT 规则指向新端口。"""
    changed = 0
    for ipt in ("iptables", "ip6tables"):
        if not has(ipt):
            continue
        _, out = runs([ipt, "-t", "nat", "-S", "PREROUTING"])
        for line in out.splitlines():
            if not line.startswith("-A PREROUTING") or not re.search(r"--to-destination :%d$" % old, line):
                continue
            rule = line.split()[2:]
            runs([ipt, "-t", "nat", "-D", "PREROUTING"] + rule)
            rule[-1] = ":%d" % new
            runs([ipt, "-t", "nat", "-A", "PREROUTING"] + rule)
            changed += 1
    if changed:
        runs("netfilter-persistent save >/dev/null 2>&1; service iptables save >/dev/null 2>&1", shell=True)
    return changed


def sb_check(path):
    if not os.path.exists(SB_BIN):
        return True, ""
    rc, out = runs([SB_BIN, "check", "-c", path])
    return rc == 0, out


@serialized
def do_reset(items, regen=True):
    items = parse_items(items)
    paths = conf_paths()
    if not paths:
        raise RuntimeError("未安装 Sing-box (缺少 %s/sb.json)" % SB_DIR)
    cfg = load_sbjson()
    ibs = cfg.get("inbounds", [])
    texts = {p: read(p) for p in paths}
    changed = {}

    def sub_all(pattern, repl, count=0):
        for p in texts:
            texts[p] = re.sub(pattern, repl, texts[p], count=count)

    olduuid = ibs[0]["users"][0]["uuid"]
    oldtok = read_subtoken()
    old_subdir = subscription_path(oldtok) if oldtok and ("subtoken" in items or "uuid" in items and oldtok == olduuid) else None
    vm = [i for i in ibs if i.get("type") == "vmess"]
    oldpath = vm[0].get("transport", {}).get("path", "") if vm else ""
    if "uuid" in items:
        new = str(uuidlib.uuid4())
        for p in texts:
            texts[p] = texts[p].replace(olduuid, new)
        changed["uuid"] = new
        # 订阅路径默认等于UUID，必须一起更换，否则旧订阅链接继续可用
        if oldtok == olduuid:
            items.add("subtoken")
        if olduuid in oldpath:  # 默认路径 <uuid>-vm 已随UUID替换
            changed["path"] = oldpath.replace(olduuid, new)
    if oldpath and "path" not in changed and ("path" in items or "uuid" in items):
        newpath = "%s-vm" % changed.get("uuid", str(uuidlib.uuid4()))
        sub_all(r'("path":\s*")%s(")' % re.escape(oldpath), lambda m: m.group(1) + newpath + m.group(2), 1)
        changed["path"] = newpath
    if "reality" in items:
        reality = ibs[0].get("tls", {}).get("reality", {})
        oldpk, oldsid = reality.get("private_key"), (reality.get("short_id") or [""])[0]
        priv, pub = gen_reality()
        sid = secrets.token_hex(4)
        for p in texts:
            texts[p] = texts[p].replace('"%s"' % oldpk, '"%s"' % priv)
            if oldsid:
                texts[p] = texts[p].replace('"%s"' % oldsid, '"%s"' % sid)
        changed["reality"] = {"public_key": pub, "short_id": sid}
    port_moves = []
    if "ports" in items:
        used = set(inbound_ports())
        for extra in (read(os.path.join(SB_DIR, "subport.log")).strip(), str((load_json(API_CONF, None) or {}).get("port", ""))):
            if extra.isdigit():
                used.add(int(extra))
        moved = {}
        for ib in ibs:
            if ib.get("type") in ("vless", "hysteria2", "tuic", "anytls") and "listen_port" in ib:
                old = int(ib["listen_port"])
                new = free_port(used)
                used.add(new)
                sub_all(r'("listen_port":\s*)%d(?!\d)' % old, lambda m, n=new: m.group(1) + str(n))
                moved[ib["type"]] = new
                port_moves.append((ib["type"], old, new))
        changed["ports"] = moved

    if "subtoken" in items and oldtok:
        newtok = secrets.token_hex(16)
        new_subdir = subscription_path(newtok)
        if os.path.lexists(new_subdir):
            raise ApiOperationError("新订阅目录已存在，请重试")

    # 写入前备份，写入后用 sing-box check 校验，失败则回滚
    bdir = os.path.join(SB_DIR, "backup", time.strftime("%Y%m%d-%H%M%S"))
    os.makedirs(bdir, exist_ok=True)
    for p in paths:
        shutil.copy2(p, os.path.join(bdir, os.path.basename(p)))
    for p in paths:
        write(p, texts[p])
    ok, msg = sb_check(os.path.join(SB_DIR, "sb.json"))
    if not ok:
        for p in paths:
            shutil.copy2(os.path.join(bdir, os.path.basename(p)), p)
        raise ApiOperationError("新配置校验失败，已回滚")
    if "subtoken" in items and oldtok:
        moved_subdir = False
        try:
            if os.path.isdir(old_subdir):
                os.rename(old_subdir, new_subdir)
                moved_subdir = True
            write(os.path.join(SB_DIR, "subtoken.log"), newtok + "\n")
        except OSError:
            try:
                if moved_subdir:
                    os.rename(new_subdir, old_subdir)
            finally:
                for path in paths:
                    shutil.copy2(os.path.join(bdir, os.path.basename(path)), path)
            raise
        changed["subtoken"] = newtok
    if "reality" in changed:
        write(os.path.join(SB_DIR, "public.key"), changed["reality"]["public_key"] + "\n")
    for typ, old, new in port_moves:
        if typ in ("hysteria2", "tuic"):
            iptables_retarget(old, new)
    _keep_backups(os.path.join(SB_DIR, "backup"), 10)
    svc_restart("sing-box")
    share_cmd = os.environ.get("SB_SHARE_CMD")  # 测试用：替换 sb --share
    if regen and (share_cmd or os.path.exists(SB_CMD)):
        # 由 sb.sh 重新生成分享链接/订阅文件，并推送 Gitlab 与 TG（已设置时）
        runs(share_cmd or "cd /root && bash %s --share >/dev/null 2>&1" % SB_CMD, timeout=240, shell=True)
    entry = {"time": fmt_ts(time.time()), "items": sorted(items), "changed": sorted(changed)}
    with open(RESET_LOG, "a", encoding="utf-8") as f:
        f.write(json.dumps(entry, ensure_ascii=False) + "\n")
    res = {"changed": changed, "items": sorted(items), "backup": bdir, "active": svc_active("sing-box")}
    res.update(get_links())
    return res


def _keep_backups(d, n, preserve=()):
    try:
        protected = {os.path.abspath(path) for path in preserve if path}
        active = read(os.path.join(SB_DIR, ".upgrade-current")).strip()
        if active:
            protected.add(os.path.abspath(active))
        paths = [entry.path for entry in os.scandir(d) if entry.is_dir(follow_symlinks=False)
                 and os.path.abspath(entry.path) not in protected]
        for old in sorted(paths, key=os.path.getmtime)[:-n]:
            shutil.rmtree(old, ignore_errors=True)
    except OSError:
        pass


def last_reset():
    lines = read(RESET_LOG).strip().splitlines()
    return load_json_str(lines[-1]) if lines else None


def load_json_str(s):
    try:
        return json.loads(s)
    except ValueError:
        return None


# ---------------------------------------------------------------- 定时重置 / 泄露检测
@serialized
def schedule(p):
    """定时自动重置：mode = off | daily | weekly，items 同 reset。"""
    mode = p.get("mode")
    marker = "sbagent.py reset --cron"
    if mode is None:
        return {"cron": cron_get(marker)}
    if mode not in ("off", "daily", "weekly"):
        raise ApiInputError("mode 只能是 off/daily/weekly")
    if mode == "off":
        cron_del(marker)
    else:
        items = ",".join(sorted(parse_items(p.get("items") or "all")))
        when = "0 4 * * *" if mode == "daily" else "0 4 * * 1"
        cron_set(marker, "%s python3 %s reset --cron %s >/dev/null 2>&1" % (when, os.path.abspath(__file__), items))
    return {"cron": cron_get(marker)}


@serialized
def leak_conf(p=None):
    conf = load_json(LEAK_CONF, None) or {"enabled": False, "threshold": 10, "hours": 24,
                                          "action": "notify", "items": "all"}
    if p:
        for k in ("enabled", "threshold", "hours", "action", "items"):
            if k in p:
                conf[k] = p[k]
        conf["enabled"] = bool(conf["enabled"])
        conf["threshold"] = int(conf["threshold"])
        conf["hours"] = float(conf["hours"])
        if conf["threshold"] < 1 or not 0 < conf["hours"] <= 720:
            raise ApiInputError("阈值需≥1，统计时长需在 0~720 小时之间")
        if conf["action"] not in ("notify", "reset"):
            raise ApiInputError("action 只能是 notify/reset")
        conf["items"] = ",".join(sorted(parse_items(conf.get("items") or "all")))
        write(LEAK_CONF, json.dumps(conf, ensure_ascii=False))
        marker = "sbagent.py leakcheck"
        if conf["enabled"]:
            cron_set(marker, "15 * * * * python3 %s leakcheck --auto >/dev/null 2>&1" % os.path.abspath(__file__))
        else:
            cron_del(marker)
    return conf


def leak_check(auto=False):
    conf = leak_conf()
    recs = filter_recs(all_records(), conf["hours"], hide_local=True)
    ips = collections.Counter(r["src"] for r in recs if r["src"] and not r.get("err") and r.get("dst"))
    res = {"hours": conf["hours"], "threshold": conf["threshold"], "unique_ips": len(ips),
           "ips": ips.most_common(50), "exceeded": len(ips) > conf["threshold"], "action": None}
    if auto and conf.get("enabled") and res["exceeded"]:
        last = last_reset()
        if last and time.time() - time.mktime(time.strptime(last["time"], "%Y-%m-%d %H:%M:%S")) < conf["hours"] * 3600:
            res["action"] = "skip(最近已重置)"
            return res
        host = socket.gethostname()
        text = "⚠️ Sing-box-yg 泄露检测 [%s]\n%s小时内出现 %d 个不同源IP (阈值 %d)\nTop: %s" % (
            host, conf["hours"], len(ips), conf["threshold"], ", ".join(ip for ip, _ in ips.most_common(10)))
        if conf.get("action") == "reset":
            do_reset(conf.get("items") or "all")
            res["action"] = "reset"
            text += "\n已自动重置参数，新节点已推送(如已设置TG)。"
        else:
            res["action"] = "notify"
        tg_send(text)
    return res


def tg_send(text):
    sh = read(os.path.join(SB_DIR, "sbtg.sh"))
    m1 = re.search(r"api\.telegram\.org/bot([^/\s\"']+)/sendMessage", sh)
    m2 = re.search(r"chat_id=(\S+)", sh)
    if not (m1 and m2 and has("curl")):
        return False
    rc, _ = runs(["curl", "-s", "-m", "15", "-X", "POST", "https://api.telegram.org/bot%s/sendMessage" % m1.group(1),
                  "-d", "chat_id=" + m2.group(1), "--data-urlencode", "text=" + text])
    return rc == 0


# ---------------------------------------------------------------- 流量统计
# 数据来源：sing-box 自带的 Clash API（仅监听 127.0.0.1，随机 secret）。
# 每 2 秒读取一次活动连接的累计上/下行字节，与服务器总流量对账：
# 两次采样之间关闭的连接，其未采到的字节按比例归到刚消失的连接，否则记为“短连接(未识别)”，
# 因此按 IP/网址 汇总的流量之和与服务器总流量一致。按小时聚合写入 SQLite。
SHORT_HOST = "(短连接/未识别)"


@serialized
def traffic_conf(p=None):
    conf = load_json(CLASH_CONF, None) or {}
    conf.setdefault("retain_days", 90)
    if p and "retain_days" in p:
        d = int(p["retain_days"])
        if not 1 <= d <= 3650:
            raise ApiInputError("保留天数需在 1~3650 之间")
        conf["retain_days"] = d
        if conf.get("port"):
            write(CLASH_CONF, json.dumps(conf), 0o600)
    return conf


def managed_clash(conf):
    port, secret = conf.get("port"), conf.get("secret")
    if type(port) is int and 0 < port <= 65535 and isinstance(secret, str) and secret:
        return {"external_controller": "127.0.0.1:%d" % port, "secret": secret}
    return None


def configured_clash(cfg):
    experimental = cfg.get("experimental")
    return experimental.get("clash_api") if isinstance(experimental, dict) else None


def traffic_enabled(cfg=None, conf=None):
    desired = managed_clash(traffic_conf() if conf is None else conf)
    clash = configured_clash(load_sbjson() if cfg is None else cfg)
    return bool(desired) and isinstance(clash, dict) and all(clash.get(k) == v for k, v in desired.items())


def json_fields(clean, start):
    """返回 JSONC 对象的字段位置，用于修改单个选项而保留配置注释与行号。"""
    fields = {}
    pos = JSON_SPACE.match(clean, start + 1).end()
    while clean[pos] != "}":
        key_start = pos
        name, key_end = JSON_DECODER.raw_decode(clean, pos)
        colon = JSON_SPACE.match(clean, key_end).end()
        value_start = JSON_SPACE.match(clean, colon + 1).end()
        _, end = JSON_DECODER.raw_decode(clean, value_start)
        if name in fields:
            raise ValueError("配置包含重复字段：" + name)
        fields[name] = (key_start, value_start, end)
        pos = JSON_SPACE.match(clean, end).end()
        if clean[pos] == ",":
            pos = JSON_SPACE.match(clean, pos + 1).end()
    return fields


def insert_json_field(text, fields, start, content):
    pos = list(fields.values())[-1][2] if fields else start + 1
    return text[:pos] + ("," if fields else "") + content + text[pos:]


def remove_json_field(text, without_comments, fields, name):
    names = list(fields)
    index = names.index(name)
    start, _, end = fields[name]
    previous_end = fields[names[index - 1]][2] if index else end
    comma = JSON_SPACE.match(without_comments, previous_end).end()
    keep_lines = re.sub(r"[^\r\n]", "", text[start:end])
    if without_comments[comma] != ",":
        return text[:start] + keep_lines + text[end:]
    if index:
        return text[:comma] + text[comma + 1:start] + keep_lines + text[end:]
    return text[:start] + keep_lines + text[end:comma] + text[comma + 1:]


def edit_clash(text, desired, on, preserve_custom=False):
    without_comments = mask_json_comments(text)
    clean = mask_trailing_commas(without_comments)
    cfg = json.loads(clean)
    if not isinstance(cfg, dict):
        raise ApiInputError("配置根节点必须为对象")
    root = JSON_SPACE.match(clean).end()
    fields = json_fields(clean, root)
    value = json.dumps(desired, separators=(",", ":"))
    payload = '"clash_api":' + value
    if "experimental" not in fields:
        return insert_json_field(text, fields, root, '"experimental":{' + payload + '}') if on else text
    _, start, end = fields["experimental"]
    experimental = cfg["experimental"]
    if not isinstance(experimental, dict):
        if on:
            raise ApiInputError("experimental 必须为对象才能附加流量统计")
        return text
    children = json_fields(clean, start)
    if "clash_api" not in children:
        # 保留原有的 experimental 对象，即使原本是空对象。
        return insert_json_field(text, children, start, '"clash_api": ' + value) if on else text
    if desired is None or experimental["clash_api"] != desired:
        if preserve_custom:
            return text
        raise ApiInputError("已有自定义 Clash API，sbagent 保留此设置")
    if on:
        return text
    if len(children) == 1 and text[start:end] == "{" + payload + "}":
        return remove_json_field(text, without_comments, fields, "experimental")
    return remove_json_field(text, without_comments, children, "clash_api")


@serialized
def set_traffic(on):
    if on and sqlite3 is None:
        raise ApiOperationError("当前 python3 缺少 sqlite3 模块，无法启用流量统计")
    active = os.path.join(SB_DIR, "sb.json")
    paths = conf_paths()
    if on and active not in paths:
        raise ApiOperationError("未安装 Sing-box（缺少 sb.json）")
    conf = traffic_conf()
    new_settings = on and managed_clash(conf) is None
    previous_clash = None
    if new_settings:
        try:
            with open(CLASH_CONF, encoding="utf-8", newline="") as f:
                previous_clash = f.read()
        except FileNotFoundError:
            pass
        used = set(inbound_ports())
        used.update(i["listen_port"] for i in (load_sbjson().get("services") or [])
                    if isinstance(i, dict) and type(i.get("listen_port")) is int)
        api = load_json(API_CONF, None) or {}
        if api.get("port"):
            used.add(int(api["port"]))
        conf.update(port=free_port(used), secret=secrets.token_hex(16))
    desired = managed_clash(conf)
    changes = []
    for path in paths:
        try:
            with open(path, encoding="utf-8", newline="") as f:
                text = f.read()
            new = edit_clash(text, desired, on, preserve_custom=not on and path != active)
        except ValueError as e:
            raise RuntimeError("%s：%s" % (os.path.basename(path), e)) from e
        if new != text:
            changes.append((path, text, new))
    originals = []
    active_changed = any(path == active for path, _, _ in changes)
    saved_clash = restart_attempted = False
    try:
        for path, text, new in changes:
            write(path, new)
            originals.append((path, text))
        if active_changed:
            ok, msg = sb_check(active)
            if not ok:
                raise ApiOperationError("配置校验失败，已回滚")
        if new_settings:
            write(CLASH_CONF, json.dumps(conf), 0o600)
            saved_clash = True
        if active_changed:
            restart_attempted = True
            rc, msg = svc_restart("sing-box")
            if rc != 0 or not _sleep_active():
                raise RuntimeError("流量采集变更后服务启动失败" + ("：" + msg[:200] if msg else ""))
    except Exception as e:
        try:
            for path, text in originals:
                write(path, text)
            if saved_clash:
                if previous_clash is None:
                    os.remove(CLASH_CONF)
                else:
                    write(CLASH_CONF, previous_clash, 0o600)
        except OSError as restore:
            raise ApiOperationError("恢复流量采集配置失败，请检查服务器配置文件") from restore
        if restart_attempted:
            rc, _ = svc_restart("sing-box")
            message = "流量采集变更失败，已恢复原配置"
            if rc != 0 or not _sleep_active():
                message += "，旧服务启动未确认"
            raise ApiOperationError(message) from e
        raise
    return {"enabled": traffic_enabled()}


def nic_iface():
    """默认路由所在网卡；取不到时返回 None（则汇总除虚拟/隧道网卡外的全部网卡）。"""
    for line in read("/proc/net/route").splitlines()[1:]:
        f = line.split()
        if len(f) > 2 and f[1] == "00000000":
            return f[0]
    for line in read("/proc/net/ipv6_route").splitlines():
        f = line.split()
        if len(f) >= 10 and f[0] == "0" * 32 and f[1] == "00" and f[9] != "lo":
            return f[9]
    return None


VIRTUAL_NIC = ("lo", "wg", "warp", "tun", "tap", "docker", "veth", "br-", "virbr", "sing", "utun", "cloudflared")


def read_nic():
    """返回 {网卡: (rx_bytes, tx_bytes)}，只含默认路由网卡（避免 WARP/隧道重复计数）。"""
    out = {}
    for line in read("/proc/net/dev").splitlines()[2:]:
        name, _, rest = line.partition(":")
        f = rest.split()
        if len(f) >= 9:
            out[name.strip()] = (int(f[0]), int(f[8]))
    main = nic_iface()
    if main and main in out:
        return {main: out[main]}
    return {k: v for k, v in out.items() if not k.startswith(VIRTUAL_NIC)}


_DB_READY = False
# 版本 >= 3.24 才支持 UPSERT；更老的系统回退到 INSERT OR IGNORE + UPDATE
HAS_UPSERT = sqlite3 is not None and sqlite3.sqlite_version_info >= (3, 24, 0)


def db_connect():
    global _DB_READY
    if sqlite3 is None:
        raise ApiOperationError("当前 python3 缺少 sqlite3 模块")
    if _DB_READY and not os.path.exists(TRAFFIC_DB):
        _DB_READY = False  # 数据库文件被删除后需要重建表
    con = sqlite3.connect(TRAFFIC_DB, timeout=15)
    con.create_function("root_domain", 1, root_domain)
    if _DB_READY:  # 建表/建索引只在每个进程首次连接时执行（原先每次刷新写入、每次查询都执行）
        return con
    con.execute("CREATE TABLE IF NOT EXISTS traffic(hour INTEGER, src TEXT, host TEXT, inbound TEXT, outbound TEXT,"
                " up INTEGER DEFAULT 0, down INTEGER DEFAULT 0, conns INTEGER DEFAULT 0,"
                " PRIMARY KEY(hour, src, host, inbound, outbound))")
    con.execute("CREATE TABLE IF NOT EXISTS total(hour INTEGER PRIMARY KEY, up INTEGER DEFAULT 0, down INTEGER DEFAULT 0)")
    con.execute("CREATE TABLE IF NOT EXISTS nic(hour INTEGER PRIMARY KEY, rx INTEGER DEFAULT 0, tx INTEGER DEFAULT 0)")
    con.execute("CREATE INDEX IF NOT EXISTS idx_traffic_src ON traffic(src)")
    con.execute("CREATE INDEX IF NOT EXISTS idx_traffic_host ON traffic(host)")
    con.commit()
    _DB_READY = True
    return con


def load_collection_state():
    state = {"version": 1, "last_commit": None, "history_since": None,
             "paused": False, "pause_since": None, "proxy_unavailable_since": None,
             "gaps": [], "truncated": False, "persisted": True}
    try:
        with open(TRAFFIC_DB + ".state.json", "rb") as source:
            saved = json.loads(source.read(32769))
        if not isinstance(saved, dict) or saved.get("version") != 1:
            return state
        def timestamp(value):
            return value if isinstance(value, (int, float)) and math.isfinite(value) and value > 0 else None
        state["last_commit"] = timestamp(saved.get("last_commit"))
        state["history_since"] = timestamp(saved.get("history_since"))
        state["pause_since"] = timestamp(saved.get("pause_since"))
        state["proxy_unavailable_since"] = timestamp(saved.get("proxy_unavailable_since"))
        state["paused"] = bool(saved.get("paused") and state["pause_since"])
        gaps = saved.get("gaps")
        if isinstance(gaps, list):
            state["truncated"] = bool(saved.get("truncated") or len(gaps) > 32)
            for gap in gaps[-32:]:
                if not isinstance(gap, dict) or not timestamp(gap.get("start")):
                    continue
                end = timestamp(gap.get("end"))
                if end is not None and end < gap["start"]:
                    continue
                state["gaps"].append({"start": gap["start"], "end": end,
                                      "source": "proxy" if gap.get("source") == "proxy" else "all",
                                      "precision": gap.get("precision") if gap.get("precision") in
                                      ("pending", "estimated", "unknown") else "unknown"})
    except (OSError, ValueError, TypeError):
        pass
    return state


def collection_info():
    if COLLECTOR is not None:
        with COLLECTOR.lock:
            return dict(COLLECTOR.collection, gaps=[dict(gap) for gap in COLLECTOR.collection["gaps"]],
                        running=True, error="采集异常，请检查服务器本地状态" if COLLECTOR.error else "")
    return dict(load_collection_state(), running=False)


class TrafficCollector(threading.Thread):
    INTERVAL = 2
    FLUSH = 30

    def __init__(self):
        threading.Thread.__init__(self, daemon=True)
        self.lock = threading.Lock()
        self.flush_lock = threading.Lock()
        self.flush_paused = False
        self.source_failed_since = None
        self.source_failure_saved = False
        self.source_failure_attempted = False
        self.collection = load_collection_state()
        if self.collection["history_since"] is None:
            self.collection["history_since"] = START_TS
        for gap in self.collection["gaps"]:
            if gap["end"] is None and gap.get("source") == "proxy":
                gap.update(end=max(gap["start"], START_TS), precision="unknown")
                self.collection["persisted"] = False
        self.collection["proxy_unavailable_since"] = None
        if self.collection["paused"]:
            for gap in self.collection["gaps"]:
                if gap["end"] is None:
                    baseline = self.collection["last_commit"] or self.collection["history_since"]
                    if baseline:
                        gap["start"] = min(gap["start"], baseline)
                    gap.update(end=max(gap["start"], START_TS), precision="unknown")
            self.collection.update(paused=False, pause_since=None, persisted=False)
        elif self.collection["last_commit"] and self.collection["last_commit"] + 1 < START_TS:
            self.collection["gaps"].append({"start": self.collection["last_commit"],
                                            "end": START_TS, "precision": "unknown"})
            self.collection["persisted"] = False
        self.collection["truncated"] |= len(self.collection["gaps"]) > 32
        self.collection["gaps"] = self.collection["gaps"][-32:]
        self.seen = {}           # 连接ID -> {up, down, key}
        self.tot = None          # 上次采样的服务器总 (up, down)
        self.buckets = {}        # (hour, src, host, inbound, outbound) -> [up, down, conns]
        self.totals = {}         # hour -> [up, down]
        self.last_flush = time.time()
        self.error = ""
        self.nic_prev = None     # 网卡计数 {iface: (rx, tx)}
        self.nic = {}            # hour -> [rx, tx]
        self.last_nic = 0

    def persist_collection(self):
        # 每次成功入账或首次暂停时保存，持续故障的重试不会反复写状态文件。
        with self.lock:
            saved = dict(self.collection, gaps=[dict(gap) for gap in self.collection["gaps"]], persisted=True)
            # 小型状态文件与转换使用同一把锁，防止并发查询写回较旧的事件快照。
            try:
                write(TRAFFIC_DB + ".state.json", json.dumps(saved, separators=(",", ":")), mode=0o600)
                persisted = True
            except OSError:
                persisted = False
            self.collection["persisted"] = persisted
            self.source_failure_saved = persisted and self.source_failed_since is not None

    def proxy_failed(self, now=None):
        now = time.time() if now is None else now
        with self.lock:
            if self.source_failed_since is None:
                self.source_failed_since = now
                self.source_failure_saved = False
                self.source_failure_attempted = False
                self.collection.update(proxy_unavailable_since=now, persisted=False)
                self.collection["gaps"].append({"start": now, "end": None, "precision": "unknown", "source": "proxy"})
                self.collection["truncated"] |= len(self.collection["gaps"]) > 32
                self.collection["gaps"] = self.collection["gaps"][-32:]
            self.tot = None  # 沿用原有行为，源失联后重新建立基线，差额完整性未知。
            self.error = "代理采集源暂不可用"
            save = (now - self.source_failed_since >= self.FLUSH and
                    not self.source_failure_saved and not self.source_failure_attempted)
            if save:
                self.source_failure_attempted = True
        if save:
            self.persist_collection()

    def proxy_recovered(self, now=None):
        with self.lock:
            if self.source_failed_since is None:
                return
            for gap in self.collection["gaps"]:
                if gap["end"] is None and gap.get("source") == "proxy":
                    gap["end"] = time.time() if now is None else now
            save = self.source_failure_saved
            self.source_failed_since = None
            self.source_failure_saved = False
            self.source_failure_attempted = False
            self.collection.update(proxy_unavailable_since=None, persisted=False)
            self.error = ""
        if save:
            self.persist_collection()

    def fetch(self, conf):
        req = urllib.request.Request("http://127.0.0.1:%d/connections" % conf["port"],
                                     headers={"Authorization": "Bearer " + conf["secret"]})
        with urllib.request.urlopen(req, timeout=5) as r:
            return json.loads(r.read().decode("utf-8", "replace"))

    def sample(self, data, now=None):
        if self.flush_paused:
            return
        hour = int((now or time.time()) // 3600 * 3600)
        up_t, down_t = int(data.get("uploadTotal") or 0), int(data.get("downloadTotal") or 0)
        cur = {}
        for c in data.get("connections") or []:
            md = c.get("metadata") or {}
            chains = c.get("chains") or []
            key = (norm_ip(str(md.get("sourceIP") or "")), str(md.get("host") or md.get("destinationIP") or ""),
                   str(md.get("type") or ""), str(chains[0]) if chains else "")
            cur[str(c.get("id"))] = {"up": int(c.get("upload") or 0), "down": int(c.get("download") or 0), "key": key}
        with self.lock:
            if self.flush_paused:
                return
            if self.tot is None:  # 首次采样只建立基线，避免重复计入采集器启动前的流量
                self.tot, self.seen = (up_t, down_t), cur
                return
            restarted = up_t < self.tot[0] or down_t < self.tot[1]  # sing-box 重启后计数清零
            gu = up_t if restarted else up_t - self.tot[0]
            gd = down_t if restarted else down_t - self.tot[1]
            au = ad = 0
            for cid, c in cur.items():
                prev = None if restarted else self.seen.get(cid)
                du = max(0, c["up"] - prev["up"]) if prev else c["up"]
                dd = max(0, c["down"] - prev["down"]) if prev else c["down"]
                self._add(hour, c["key"], du, dd, 0 if prev else 1)
                au += du
                ad += dd
            # 两次采样之间关闭的连接：用总流量差额对账
            ru, rd = max(0, gu - au), max(0, gd - ad)
            gone = [] if restarted else [v for k, v in self.seen.items() if k not in cur]
            if ru or rd:
                if gone:
                    wu = sum(v["up"] for v in gone) or len(gone)
                    wd = sum(v["down"] for v in gone) or len(gone)
                    for v in gone:
                        self._add(hour, v["key"], ru * (v["up"] or 1) // wu, rd * (v["down"] or 1) // wd, 0)
                else:
                    self._add(hour, ("-", SHORT_HOST, "", ""), ru, rd, 0)
            t = self.totals.setdefault(hour, [0, 0])
            t[0] += gu
            t[1] += gd
            self.tot, self.seen = (up_t, down_t), cur

    def sample_nic(self, cur=None, now=None):
        if self.flush_paused:
            return
        cur = read_nic() if cur is None else cur
        if not cur:
            return  # 无接口数据时保留已有基线，不能把未观测到的数据记成零流量。
        hour = int((now or time.time()) // 3600 * 3600)
        with self.lock:
            if self.flush_paused:
                return
            if self.nic_prev is not None:
                rx = tx = 0
                interfaces = self.nic_prev.keys() & cur.keys()
                for k in interfaces:
                    r, t = cur[k]
                    pr, pt = self.nic_prev[k]
                    rx += r - pr if r >= pr else r  # 重启或计数器回绕后从头计
                    tx += t - pt if t >= pt else t
                if interfaces:
                    b = self.nic.setdefault(hour, [0, 0])
                    b[0] += rx
                    b[1] += tx
            self.nic_prev = cur

    def _add(self, hour, key, du, dd, conns):
        if not (du or dd or conns):
            return
        b = self.buckets.setdefault((hour,) + key, [0, 0, 0])
        b[0] += du
        b[1] += dd
        b[2] += conns

    def flush(self):
        # API 查询和后台线程共享刷新入口，避免重试批次与其它提交交错。
        with self.flush_lock:
            with self.lock:
                buckets, totals, nic = self.buckets, self.totals, self.nic
                self.buckets, self.totals, self.nic = {}, {}, {}
                self.last_flush = time.time()
            if not buckets and not totals and not nic:
                return
            con = None
            try:
                con = db_connect()
                with con:
                    if HAS_UPSERT:  # 每行一条语句、批量执行（原先每行 INSERT OR IGNORE + UPDATE 两条）
                        con.executemany(
                            "INSERT INTO traffic(hour,src,host,inbound,outbound,up,down,conns) VALUES(?,?,?,?,?,?,?,?)"
                            " ON CONFLICT(hour,src,host,inbound,outbound) DO UPDATE SET up=up+excluded.up,"
                            " down=down+excluded.down, conns=conns+excluded.conns",
                            [k + (u, d, n) for k, (u, d, n) in buckets.items()])
                        con.executemany("INSERT INTO total(hour,up,down) VALUES(?,?,?) ON CONFLICT(hour) DO UPDATE SET"
                                        " up=up+excluded.up, down=down+excluded.down", [(h, u, d) for h, (u, d) in totals.items()])
                        con.executemany("INSERT INTO nic(hour,rx,tx) VALUES(?,?,?) ON CONFLICT(hour) DO UPDATE SET"
                                        " rx=rx+excluded.rx, tx=tx+excluded.tx", [(h, r, t) for h, (r, t) in nic.items()])
                    else:
                        for k, (u, d, n) in buckets.items():
                            con.execute("INSERT OR IGNORE INTO traffic(hour,src,host,inbound,outbound) VALUES(?,?,?,?,?)", k)
                            con.execute("UPDATE traffic SET up=up+?, down=down+?, conns=conns+? WHERE hour=? AND src=? AND host=?"
                                        " AND inbound=? AND outbound=?", (u, d, n) + k)
                        for h, (u, d) in totals.items():
                            con.execute("INSERT OR IGNORE INTO total(hour) VALUES(?)", (h,))
                            con.execute("UPDATE total SET up=up+?, down=down+? WHERE hour=?", (u, d, h))
                        for h, (r, t) in nic.items():
                            con.execute("INSERT OR IGNORE INTO nic(hour) VALUES(?)", (h,))
                            con.execute("UPDATE nic SET rx=rx+?, tx=tx+? WHERE hour=?", (r, t, h))
            except Exception as error:
                # 写入失败后暂停新增采样，防止持续故障令待重试明细无限增长。
                with self.lock:
                    first_pause = not self.flush_paused
                    if first_pause:
                        since = time.time()
                        self.collection.update(paused=True, pause_since=since, persisted=False)
                        self.collection["gaps"].append({"start": since, "end": None, "precision": "pending"})
                        self.collection["truncated"] |= len(self.collection["gaps"]) > 32
                        self.collection["gaps"] = self.collection["gaps"][-32:]
                    self.flush_paused = True
                    self.error = "数据库暂不可用，采集已暂停"
                    for name, pending in (("buckets", buckets), ("totals", totals), ("nic", nic)):
                        target = getattr(self, name)
                        if not target:
                            setattr(self, name, pending)
                            continue
                        for key, values in pending.items():
                            current = target.setdefault(key, [0] * len(values))
                            for index, value in enumerate(values):
                                current[index] += value
                if first_pause:
                    self.persist_collection()
                raise
            finally:
                if con is not None:
                    con.close()
            with self.lock:
                committed = time.time()
                self.collection["last_commit"] = committed
                if self.flush_paused:
                    # 沿用累计计数基线补回暂停期间总量，细分时间与连接归属精度降低。
                    for gap in self.collection["gaps"]:
                        if gap["end"] is None and gap.get("source") != "proxy":
                            gap.update(end=committed, precision="estimated")
                    self.collection.update(paused=False, pause_since=None)
                    self.flush_paused = False
                    self.error = "代理采集源暂不可用" if self.source_failed_since is not None else ""
            self.persist_collection()

    def run(self):
        while True:
            if time.time() - self.last_nic >= 60:  # 网卡流量每分钟采样，不依赖 Clash API
                self.last_nic = time.time()
                try:
                    self.sample_nic()
                except Exception as e:
                    self.error = "网卡采集暂不可用"
            try:
                conf = traffic_conf()
                if self.flush_paused:
                    pass  # 仍按 FLUSH 周期重试已有批次，期间保留暂停状态反馈。
                elif traffic_enabled(conf=conf):
                    self.sample(self.fetch(conf))
                    self.proxy_recovered()
                    self.error = ""
                else:
                    self.tot = None
                    self.proxy_recovered()  # 停用后结束当前故障段，保留此前的未知差额历史。
                    time.sleep(10)
            except Exception:  # sing-box 重启或未就绪，响应仅提供固定状态文案。
                self.proxy_failed()
            if time.time() - self.last_flush >= self.FLUSH:
                try:
                    self.flush()
                except Exception as e:
                    self.error = "数据库暂不可用，采集已暂停"
            time.sleep(self.INTERVAL)


COLLECTOR = None  # serve 模式下启用

SLD = {"co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go"}


def root_domain(host):
    """主域名：www.a.example.com -> example.com，a.example.co.uk -> example.co.uk；IP 原样返回。"""
    h = (host or "").strip(".").lower()
    if not h or ":" in h or re.match(r"^\d+\.\d+\.\d+\.\d+$", h) or "." not in h:
        return h
    parts = h.split(".")
    if len(parts) >= 3 and len(parts[-1]) == 2 and parts[-2] in SLD:
        return ".".join(parts[-3:])
    return ".".join(parts[-2:])


TRAFFIC_GROUPS = {
    "ip": "src", "host": "host", "inbound": "inbound", "outbound": "outbound",
    "domain": "root_domain(host)",
    "ip_host": "src || ' -> ' || host",
    "ip_inbound": "src || ' · ' || inbound",
    "month": "strftime('%Y-%m', hour, 'unixepoch', 'localtime')",
    "day": "strftime('%Y-%m-%d', hour, 'unixepoch', 'localtime')",
    "hour": "strftime('%Y-%m-%d %H:00', hour, 'unixepoch', 'localtime')",
}


def utc_offset():
    """服务器本地时间相对 UTC 的秒数（含夏令时）。"""
    return -time.altzone if time.localtime().tm_isdst > 0 else -time.timezone


def traffic_range(p):
    end = parse_when(p.get("end"), time.time())
    if p.get("hours") not in (None, ""):
        start = end - float(p["hours"]) * 3600
    else:
        start = parse_when(p.get("start"), end - 86400)
    if start >= end:
        raise ApiInputError("开始时间需早于结束时间")
    return int(start // 3600 * 3600), end


def query_traffic(p):
    if COLLECTOR is not None and (not COLLECTOR.flush_paused or time.time() - COLLECTOR.last_flush >= COLLECTOR.FLUSH):
        try:
            COLLECTOR.flush()
        except Exception:
            if not COLLECTOR.flush_paused:
                raise
    timeline = p.get("timeline") is True
    if not os.path.exists(TRAFFIC_DB):
        result = {"enabled": traffic_enabled(), "rows": [], "total": {"up": 0, "down": 0, "sampled": 0},
                  "matched": {"up": 0, "down": 0, "conns": 0},
                  "nic": {"rx": 0, "tx": 0, "since": "", "sampled": 0}, "range": [],
                  "collection": collection_info()}
        if timeline:
            result.update(buckets=[], truncated=False)
        return result
    start, end = traffic_range(p)
    group = p.get("group") or "ip"
    if group not in TRAFFIC_GROUPS:
        raise ValueError("group 只能是：" + ",".join(TRAFFIC_GROUPS))
    where, args = ["hour >= ?", "hour < ?"], [start, end]
    for field, col in (("ip", "src"), ("host", "host"), ("inbound", "inbound"), ("outbound", "outbound")):
        v = str(p.get(field) or "").strip()
        if v:
            where.append("%s LIKE ? ESCAPE '\\'" % col)
            args.append("%" + v.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%")
    for field, col in (("ip_exact", "src"), ("host_exact", "host"), ("domain_exact", "root_domain(host)")):
        v = str(p.get(field) or "").strip()
        if v:
            where.append("%s = ?" % col)
            args.append(v)
    limit = max(1, min(int(p.get("limit") or 200), 5000))
    key = TRAFFIC_GROUPS[group]
    # 注意：ORDER BY 表达式中的 up/down 会解析为表字段而非 SUM 别名，必须写聚合函数
    sort = {"up": "SUM(up) DESC", "down": "SUM(down) DESC", "conns": "SUM(conns) DESC"}.get(p.get("sort"), "SUM(up) + SUM(down) DESC")
    order = "k" if group in ("day", "hour", "month") else sort
    w = " AND ".join(where)
    con = db_connect()
    buckets = []
    try:
        con.execute("BEGIN")  # 同一响应的小时序列、筛选合计及网卡覆盖使用同一快照
        rows = []
        if timeline:
            buckets = con.execute(
                "WITH matched AS (SELECT hour, SUM(up) AS up, SUM(down) AS down, SUM(conns) AS conns,"
                " COUNT(DISTINCT src) AS ips, COUNT(DISTINCT host) AS hosts FROM traffic WHERE " + w +
                " GROUP BY hour), hours AS (SELECT hour FROM matched UNION SELECT hour FROM total"
                " WHERE hour >= ? AND hour < ? UNION SELECT hour FROM nic WHERE hour >= ? AND hour < ?)"
                " SELECT hours.hour, COALESCE(matched.up, 0), COALESCE(matched.down, 0),"
                " COALESCE(matched.conns, 0), COALESCE(matched.ips, 0), COALESCE(matched.hosts, 0),"
                " nic.rx, nic.tx, COALESCE(total.up, 0), COALESCE(total.down, 0), total.hour IS NOT NULL FROM hours"
                " LEFT JOIN matched ON matched.hour = hours.hour LEFT JOIN nic ON nic.hour = hours.hour"
                " LEFT JOIN total ON total.hour = hours.hour ORDER BY hours.hour DESC LIMIT ?",
                args + [start, end, start, end, 5001]).fetchall()
        else:
            rows = con.execute("SELECT %s AS k, SUM(up) AS up, SUM(down) AS down, SUM(conns), COUNT(DISTINCT src),"
                               " COUNT(DISTINCT host), MIN(hour), MAX(hour) FROM traffic WHERE %s GROUP BY k ORDER BY %s LIMIT ?"
                               % (key, w, order), args + [limit]).fetchall()
        grouped = buckets if timeline else rows
        if len(grouped) < (5001 if timeline else limit):
            # 完整分组已经覆盖筛选集合，合计直接复用，避免再次扫描 traffic。
            m = tuple(sum(row[col] or 0 for row in grouped) for col in (1, 2, 3))
        else:
            m = con.execute("SELECT SUM(up), SUM(down), SUM(conns) FROM traffic WHERE " + w, args).fetchone()
        t = con.execute("SELECT SUM(up), SUM(down), COUNT(*) FROM total WHERE hour >= ? AND hour < ?", (start, end)).fetchone()
        n = con.execute("SELECT SUM(rx), SUM(tx), COUNT(*) FROM nic WHERE hour >= ? AND hour < ?", (start, end)).fetchone()
        n0 = con.execute("SELECT MIN(hour) FROM nic").fetchone()
    finally:
        con.close()
    collection = collection_info()
    result = {
        "enabled": traffic_enabled(), "group": group, "range": [fmt_ts(start), fmt_ts(end)],
        "rows": [{"key": r[0], "up": r[1] or 0, "down": r[2] or 0, "conns": r[3] or 0, "ips": r[4], "hosts": r[5],
                  "first": fmt_ts(r[6]), "last": fmt_ts(r[7] + 3599)} for r in rows],
        "matched": {"up": m[0] or 0, "down": m[1] or 0, "conns": m[2] or 0},
        "total": {"up": t[0] or 0, "down": t[1] or 0, "sampled": t[2]},
        "nic": {"rx": n[0] or 0, "tx": n[1] or 0, "since": fmt_ts(n0[0]) if n0 and n0[0] else "", "sampled": n[2]},
        "tzoff": utc_offset(),  # 日期/小时分组键使用服务器本地时间，面板据此换算
        "collector": collection.get("error") if COLLECTOR is not None else None,
        "collection": collection,
    }
    if timeline:
        fields = ("t", "up", "down", "conns", "ips", "hosts", "rx", "tx", "proxyUp", "proxyDown", "proxySampled")
        result.update(buckets=[dict(zip(fields, row)) for row in reversed(buckets[:5000])], truncated=len(buckets) > 5000)
    return result


def purge_traffic(p):
    """删除 [start, end) 时间段的流量记录；只给 days 时删除 days 天以前的全部记录。"""
    if p.get("days") not in (None, ""):
        start, end = 0, time.time() - float(p["days"]) * 86400
    else:
        start, end = parse_when(p.get("start"), 0), parse_when(p.get("end"))
        if end is None:
            raise ApiInputError("请指定结束时间 end 或保留天数 days")
    if not os.path.exists(TRAFFIC_DB):
        return {"removed": 0}
    con = db_connect()
    try:
        with con:
            n = con.execute("DELETE FROM traffic WHERE hour >= ? AND hour < ?", (start, end)).rowcount
            con.execute("DELETE FROM total WHERE hour >= ? AND hour < ?", (start, end))
            con.execute("DELETE FROM nic WHERE hour >= ? AND hour < ?", (start, end))
        con.execute("VACUUM")
    finally:
        con.close()
    return {"removed": n, "range": [fmt_ts(start), fmt_ts(end)], "db_size": os.path.getsize(TRAFFIC_DB)}


def traffic_info(cfg=None):
    conf = traffic_conf()
    collection = collection_info()
    return {"enabled": traffic_enabled(cfg, conf), "available": sqlite3 is not None,
            "db_size": os.path.getsize(TRAFFIC_DB) if os.path.exists(TRAFFIC_DB) else 0,
            "retain_days": conf.get("retain_days"),
            "collector": (collection.get("error") or "ok") if COLLECTOR is not None else None,
            "collection": collection}


# ---------------------------------------------------------------- 远程升级（脚本 sb.sh 与 sbagent.py）
# 只从内置的仓库地址（HTTPS，校验证书）下载，API 不接受任何下载地址参数；
# 下载内容需通过 bash -n / Python 编译校验，替换前备份；重启后 sbagent 未能稳定运行则自动回滚。
UPGRADE_LOCK = threading.Lock()


class UpdateRedirect(urllib.request.HTTPRedirectHandler):
    """升级源可以跳转到 HTTPS 下载站，但不得降级传输。"""
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if urlsplit(newurl).scheme != "https":
            raise ApiInputError("升级下载拒绝非 HTTPS 重定向")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def http_get(url, limit=8 * 1024 * 1024):
    source = urlsplit(url)
    local = source.scheme == "http" and source.hostname in ("127.0.0.1", "::1", "localhost")
    if source.scheme != "https" and not local:
        raise ApiInputError("升级下载需要 HTTPS，仅本机回环地址可使用 HTTP")
    opener = urllib.request.build_opener(UpdateRedirect())
    req = urllib.request.Request(url, headers={"User-Agent": "sbagent/" + VERSION})
    for attempt in range(3):
        try:
            with opener.open(req, timeout=30) as r:
                if r.status != 200 or r.headers.get("Content-Range") is not None:
                    raise ApiOperationError("升级下载未返回完整文件")
                size = r.headers.get("Content-Length")
                data = r.read(limit + 1)
                if size is not None and (not re.fullmatch(r"[0-9]{1,20}", size) or int(size) != len(data)):
                    raise ApiOperationError("升级下载长度校验失败")
            break
        except urllib.error.HTTPError as e:
            e.close()
            if e.code not in (429, 502, 503, 504):
                raise
            if attempt == 2:
                raise ApiOperationError("下载源暂时繁忙（HTTP %d，已尝试 3 次）" % e.code) from e
            delay = 2 ** attempt + secrets.randbelow(1000) / 1000
            retry_after = e.headers.get("Retry-After", "") if e.headers else ""
            if re.fullmatch(r"[0-9]{1,5}", retry_after):
                delay = min(5, int(retry_after))
            time.sleep(delay)
    if len(data) > limit:
        raise ApiOperationError("升级下载内容过大")
    return data


def script_version():
    return read(os.path.join(SB_DIR, "v")).strip()


def first_version(text):
    line = (text.splitlines() or [""])[0]
    version = line.split("更新内容")[0].strip()
    if not re.fullmatch(r"v[0-9]+(?:\.[0-9]+){1,3}", version):
        raise ApiOperationError("脚本发布版本格式错误，未更新")
    return version


def check_script(data):
    if not data.startswith(b"#!/bin/bash") or b"sbrepo=" not in data:
        raise ApiOperationError("下载的 sb.sh 内容异常")
    if not has("bash"):
        raise ApiOperationError("缺少 Bash，无法校验升级脚本语法")
    tmp = os.path.join(SB_DIR, ".sb.sh.check")
    with open(tmp, "wb") as f:
        f.write(data)
    try:
        rc, out = runs(["bash", "-n", tmp])
    finally:
        os.remove(tmp)
    if rc != 0:
        raise ApiOperationError("下载的 sb.sh 语法校验失败")


def check_agent(data):
    text = data.decode("utf-8")
    import ast
    tree = ast.parse(text, "sbagent.py")
    functions = {node.name for node in tree.body if isinstance(node, ast.FunctionDef)}
    versions = [node.value for node in tree.body if isinstance(node, ast.Assign)
                and any(isinstance(t, ast.Name) and t.id == "VERSION" for t in node.targets)]
    version = getattr(versions[0], "value", None) if len(versions) == 1 else None
    if len(versions) == 1 and sys.version_info < (3, 8):
        version = getattr(versions[0], "s", None)
    if (not {"serve", "main"} <= functions or not isinstance(version, str)
            or not re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,3}", version)):
        raise ApiOperationError("下载的 sbagent.py 内容异常")
    compile(tree, "sbagent.py", "exec")
    return version


def upgrade_current(bdir):
    return read(os.path.join(SB_DIR, ".upgrade-current")).strip() == os.path.abspath(bdir)


@serialized
def restore_upgrade(bdir):
    """只恢复仍拥有事务标记的升级，文件目标来自清单而非备份模块的 __file__。"""
    if not upgrade_current(bdir):
        return False
    manifest = load_json(os.path.join(bdir, "upgrade.json"))
    if not manifest or not isinstance(manifest.get("files"), list):
        raise ApiOperationError("升级备份清单缺失，请检查备份目录")
    for item in manifest["files"]:
        if item["existed"]:
            atomic_copy(os.path.join(bdir, item["backup"]), item["path"])
        elif os.path.lexists(item["path"]):
            os.remove(item["path"])
        staged = item.get("staged")
        if staged and os.path.exists(staged):
            os.remove(staged)
    previous = manifest.get("previous")
    if previous:
        write(os.path.join(SB_DIR, ".upgrade-current"), previous, 0o600)
    else:
        os.remove(os.path.join(SB_DIR, ".upgrade-current"))
    return True


def upgrade_watchdog(bdir):
    """独立看护持有文件锁检查归属，避免旧看护覆盖后续升级。"""
    restart = ["rc-service", "sbagent", "restart"] if is_alpine() else ["systemctl", "restart", "sbagent"]
    time.sleep(2)
    with STATE_LOCK:
        if not upgrade_current(bdir):
            return False
        manifest = load_json(os.path.join(bdir, "upgrade.json"), {})
        if not manifest.get("published"):
            if restore_upgrade(bdir):
                runs(restart)
            return False
        rc, _ = runs(restart)
    time.sleep(4)
    healthy = rc == 0
    for _ in range(3):
        time.sleep(2)
        if not svc_active("sbagent"):
            healthy = False
    with STATE_LOCK:
        if not upgrade_current(bdir):
            return False
        if healthy:
            os.remove(os.path.join(SB_DIR, ".upgrade-current"))
            return True
        if restore_upgrade(bdir):
            runs(restart)
    return False


def restart_detached(bdir):
    """用未替换的备份模块启动看护，使其在服务进程退出后仍能恢复文件。"""
    code = "import os,runpy,sys; os.environ['SB_DIR']=sys.argv[3]; runpy.run_path(sys.argv[1])['upgrade_watchdog'](sys.argv[2])"
    command = [sys.executable, "-c", code, os.path.join(bdir, "sbagent.py"), os.path.abspath(bdir), os.path.abspath(SB_DIR)]
    if not is_alpine():
        if not has("systemd-run"):
            raise ApiOperationError("缺少 systemd-run，无法启动独立升级看护")
        rc, _ = runs(["systemd-run", "--unit", "sbagent-" + os.path.basename(bdir)] + command)
        if rc != 0:
            raise ApiOperationError("独立升级看护启动失败")
        return True
    subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True)
    return True


@serialized
def do_upgrade(p=None):
    if not UPGRADE_LOCK.acquire(False):
        raise ApiOperationError("已有升级正在进行")
    try:
        sb_src = http_get(UPDATE_BASE + "/sb.sh")
        ag_src = http_get(UPDATE_BASE + "/sbagent.py")
        ver_txt = http_get(UPDATE_BASE + "/version").decode("utf-8-sig")
        check_script(sb_src)
        new_agent = check_agent(ag_src)
        new_script = first_version(ver_txt)
        old = {"script": script_version(), "agent": VERSION}
        me = os.path.abspath(__file__)
        if not os.path.isfile(me):
            raise ApiOperationError("当前 agent 文件缺失，无法创建可靠的升级备份")
        backup_root = os.path.abspath(os.path.join(SB_DIR, "backup"))
        os.makedirs(backup_root, exist_ok=True)
        bdir = tempfile.mkdtemp(prefix="upgrade-" + time.strftime("%Y%m%d-%H%M%S") + "-", dir=backup_root)
        files = ((os.path.abspath(SB_SCRIPT), sb_src, 0o755, "sb"), (me, ag_src, 0o644, "sbagent.py"),
                 (os.path.abspath(os.path.join(SB_DIR, "v")), (new_script + "\n").encode(), 0o600, "v"))
        manifest = {"published": False, "files": [], "previous": read(os.path.join(SB_DIR, ".upgrade-current")).strip()}
        staged = []
        marked = False
        try:
            for path, data, mode, name in files:
                existed = os.path.lexists(path)
                if existed:
                    shutil.copy2(path, os.path.join(bdir, name))
                item = {"path": path, "backup": name, "existed": existed}
                manifest["files"].append(item)
                fd, tmp = tempfile.mkstemp(prefix="." + os.path.basename(path) + ".upgrade-", dir=os.path.dirname(path) or ".")
                item["staged"] = tmp
                staged.append((tmp, path))
                with os.fdopen(fd, "wb") as target:
                    target.write(data)
                os.chmod(tmp, mode)
            write(os.path.join(bdir, "upgrade.json"), json.dumps(manifest), 0o600)
            write(os.path.join(SB_DIR, ".upgrade-current"), os.path.abspath(bdir), 0o600)
            marked = True
            restarting = svc_active("sbagent")
            if restarting:
                restart_detached(bdir)  # 先启动看护，再发布；看护等待当前文件锁释放。
            for tmp, path in staged:
                os.replace(tmp, path)
            manifest["published"] = True
            write(os.path.join(bdir, "upgrade.json"), json.dumps(manifest), 0o600)
            if not restarting:
                os.remove(os.path.join(SB_DIR, ".upgrade-current"))
        except Exception:
            if marked or upgrade_current(bdir):
                marked = True
                restore_upgrade(bdir)
            raise
        finally:
            for tmp, _ in staged:
                if os.path.exists(tmp):
                    os.remove(tmp)
            if not marked:
                shutil.rmtree(bdir, ignore_errors=True)
            _keep_backups(backup_root, 10, preserve=(bdir, manifest["previous"]))
        return {"from": old, "to": {"script": new_script, "agent": new_agent}, "restarting": restarting, "backup": bdir}
    finally:
        UPGRADE_LOCK.release()


# ---------------------------------------------------------------- 远程升级 sing-box 内核
# 只从 SagerNet 官方 GitHub Releases（HTTPS，校验证书）下载；参数只接受严格格式的版本号，不接受下载地址。
# 新内核需能运行并报告相同版本、并通过本机配置的 sing-box check，才会替换；替换前备份内核与 sb.json，
# 重启后 sing-box 不能稳定运行则恢复旧内核与配置。
CORE_RELEASE = os.environ.get("SB_CORE_RELEASE", "https://github.com/SagerNet/sing-box/releases/download")
CORE_STABLE = "1.14.11"
CORE_PRE = "1.15.0-beta.6"
CORE_STABLE_DIGESTS = {"amd64":"4ee312005becc6cdb9315508f42238d2908eac62cde895d2000aa278ec7feeec","arm64":"ec4d676f4f92b6f75065eb9b8e5ea9a3f4181d0624ba1517b5bebd4409bf4182","armv7":"a5ab2c914082f3f3c20fbb3608ffcc7fc13ca134889a0925dd46e0b64216e137"}
CORE_11410_DIGESTS = {
    "amd64": "735c69efe07748af75f29ab5cb6c75b233980cc8591cb8439b037e2d1d1d00ef",
    "arm64": "93eb704158172adbc85b44670a3dc547db43efd4613a99400e84fdc079de7578",
    "armv7": "5f33cc0f630952d4440ab578e52155c58db344dfaaae1375c91af99ae8f40f4f",
}
CORE_1149_DIGESTS = {
    "amd64": "24cadd90f6907ea0c5786a7dd61a3bfc1aa6b6fd0c4455fcf8737b57f6018f33",
    "arm64": "4b5430e10694163a03abe0781213a4e1d9120394c21b65edcd6337d1b3a0d505",
    "armv7": "10c9e594182f92185281fd7c860d50541ccbff7c2b95bfb141e7c006ab8a3cba",
}
CORE_PRE_DIGESTS = {"amd64":"740f5378fe1b4c31385755837ebfbd3a87aed2c70dbbd6fd43331202e7d0d340","arm64":"e7d0ac9c8d62d5d60ea915da9a4746845fc98321df15bfa2206d92b1430e296d","armv7":"7778f9debf1c908af9815055f6415ba6ff107a5f0f0b23c7b5bf33914e5c1225"}
CORE_BETA1_DIGESTS = {
    "amd64": "de79d0b54d1e633072b97500d914ee22917cbe5cd328b01a1d2a74dc6cc1d686",
    "arm64": "272396291a0341e97e93fb76e54ed184f4160b3f428f84828410c3fbfd918257",
    "armv7": "db4b84688cc0b4eb8d5f52757acab1cd2c73f8d69683ab85b744afdb5e2f17b7",
}
CORE_ALPHA17_DIGESTS = {
    "amd64": "dfe082f0966eb185aa96c6a1ad4810a16d58483597c1bc80f181d47a6b019061",
    "arm64": "974c5535153c4d590ab093189a00a6928459cd48f1c1bebaee774f93885af883",
    "armv7": "f1cec3338088e4fa2275bbc64a5d1aa4e454bbb36ad5db1608bdd9a79a60b6f3",
}
CORE_VERSION_RE = re.compile(r"^\d{1,3}\.\d{1,3}\.\d{1,3}(-(alpha|beta|rc)\.\d{1,3})?$")
CORE_LOCK = threading.Lock()


def core_arch():
    m = os.uname().machine if hasattr(os, "uname") else ""
    return {"x86_64": "amd64", "aarch64": "arm64", "armv7l": "armv7"}.get(m)


def ver_key(v):
    main, _, pre = v.partition("-")
    nums = [int(x) for x in main.split(".")]
    if not pre:
        return nums + [1, 0]
    kind, _, n = pre.partition(".")
    return nums + [0, {"alpha": 0, "beta": 1, "rc": 2}.get(kind, 0) * 1000 + int(n or 0)]


def core_version_allowed(v):
    return isinstance(v, str) and bool(CORE_VERSION_RE.fullmatch(v))


def core_versions():
    """正式版与测试版独立选择，索引不可用时使用各自已核验的版本。"""
    vers = []
    try:
        vers = json.loads(http_get("https://data.jsdelivr.com/v1/package/gh/SagerNet/sing-box", 2 * 1024 * 1024)).get("versions", [])
    except Exception:
        pass
    if not isinstance(vers, list) or not vers:
        try:
            rels = json.loads(http_get("https://api.github.com/repos/SagerNet/sing-box/releases?per_page=30", 4 * 1024 * 1024))
            vers = [r.get("tag_name", "").lstrip("v") for r in rels]
        except (OSError, ValueError, TypeError, AttributeError):
            vers = []
    vers = sorted({CORE_STABLE, CORE_PRE} | {v for v in vers if core_version_allowed(v)}, key=ver_key, reverse=True)
    return {"latest": next(v for v in vers if "-" not in v),
            "prerelease": next(v for v in vers if "-" in v)}


def core_digest(version, cpu, asset):
    if version == CORE_STABLE:
        return CORE_STABLE_DIGESTS[cpu]
    if version == "1.14.10":
        return CORE_11410_DIGESTS[cpu]
    if version == "1.15.0-beta.1":
        return CORE_BETA1_DIGESTS[cpu]
    if version == "1.14.9":
        return CORE_1149_DIGESTS[cpu]
    if version == CORE_PRE:
        return CORE_PRE_DIGESTS[cpu]
    if version == "1.15.0-alpha.17":
        return CORE_ALPHA17_DIGESTS[cpu]
    url = "https://api.github.com/repos/SagerNet/sing-box/releases/tags/v" + version
    release = json.loads(http_get(url, 4 * 1024 * 1024))
    if isinstance(release, dict) and release.get("immutable") is True and release.get("tag_name") == "v" + version:
        for item in release.get("assets", []):
            if item.get("name") == asset and item.get("state") == "uploaded":
                digest = item.get("digest")
                if isinstance(digest, str) and re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
                    return digest[7:]
    raise ApiOperationError("无法取得 Sing-box 官方发布的 SHA-256")


def _core_installed():
    v = sb_version()
    return v.splitlines()[0].replace("sing-box version ", "").strip() if v else ""


def core_upgrade_config(old, target):
    # 同一配置族保留实际配置；只有明确跨越 1.10 兼容模板边界才切换。
    if CORE_VERSION_RE.fullmatch(old) and old.startswith("1.10.") != target.startswith("1.10."):
        return os.path.join(SB_DIR, "sb10.json" if target.startswith("1.10.") else "sb11.json")
    return os.path.join(SB_DIR, "sb.json")


def warp_candidate(path, target):
    """仅识别 YG 单对端全路由模板，保留换行、注释和固定行号。"""
    if not core_version_allowed(target):
        return None
    native = ver_key(target) >= ver_key("1.15.0-beta.5")
    legacy = b'"allowed_ips": [\n"0.0.0.0/0",\n"::/0"\n],'
    marker = b'// YG WARP default peer (1.15+)\n\n\n'
    source, dest = (legacy, marker) if native else (marker, legacy)
    with open(path, "rb") as f:
        raw = f.read()
    if raw.count(source) != 1:
        return None
    changed = raw.replace(source, dest, 1)
    def parse(data):
        return json.loads(mask_trailing_commas(mask_json_comments(data.decode("utf-8"))))
    try:
        before = parse(raw)
        endpoints = [e for e in before.get("endpoints", []) if e.get("tag") == "warp-out"]
        if len(endpoints) != 1 or endpoints[0].get("type") != "wireguard":
            return None
        peers = endpoints[0].get("peers", [])
        if len(peers) != 1 or peers[0].get("tag") or peers[0].get("public_key") != "bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=":
            return None
        if native:
            if peers[0].pop("allowed_ips", None) != ["0.0.0.0/0", "::/0"]:
                return None
        elif "allowed_ips" not in peers[0]:
            peers[0]["allowed_ips"] = ["0.0.0.0/0", "::/0"]
        else:
            return None
        return changed if parse(changed) == before else None
    except (ValueError, AttributeError, TypeError, KeyError):
        return None


def atomic_copy(src, dest):
    fd, tmp = tempfile.mkstemp(prefix="." + os.path.basename(dest) + ".", dir=os.path.dirname(dest) or ".")
    os.close(fd)
    try:
        shutil.copy2(src, tmp)
        os.replace(tmp, dest)
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


@serialized
def do_core_upgrade(p=None):
    p = p or {}
    want = p.get("version", "latest")
    if not isinstance(want, str):
        raise ApiInputError("内核版本格式错误")
    want = want.strip()
    if want in ("latest", "prerelease"):
        want = core_versions().get(want) or ""
    if want.startswith("v"):
        want = want[1:]
    if not core_version_allowed(want):
        raise ApiInputError("内核版本格式错误（例：1.14.9 或 1.15.0-beta.1）")
    cpu = core_arch()
    if not cpu:
        raise ApiOperationError("不支持的 CPU 架构，无法自动升级内核")
    if not CORE_LOCK.acquire(False):
        raise ApiOperationError("已有内核升级正在进行")
    try:
        old = _core_installed()
        if old == want and not p.get("force"):
            return {"from": old, "to": want, "changed": False, "active": svc_active("sing-box")}
        name = "sing-box-%s-linux-%s" % (want, cpu)
        asset = name + ".tar.gz"
        digest = core_digest(want, cpu, asset)
        data = http_get("%s/v%s/%s" % (CORE_RELEASE, want, asset), 80 * 1024 * 1024)
        if not hmac.compare_digest(hashlib.sha256(data).hexdigest(), digest):
            raise ApiOperationError("Sing-box %s 内核压缩包 SHA-256 不符" % want)
        import tarfile
        import io as _io
        with tarfile.open(fileobj=_io.BytesIO(data), mode="r:gz") as tf:
            member = tf.getmember(name + "/sing-box")  # 只读取这一个文件，不解压其它内容
            if not member.isfile():
                raise ApiOperationError("压缩包内容异常")
            binary = tf.extractfile(member).read()
        active_cfg = os.path.join(SB_DIR, "sb.json")
        cfg = core_upgrade_config(old, want)
        candidate = warp_candidate(cfg, want)
        staged_cfg = None
        fd, new_bin = tempfile.mkstemp(prefix=".sing-box-core-", dir=os.path.dirname(SB_BIN) or ".")
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(binary)
            os.chmod(new_bin, 0o755)
            rc, out = runs([new_bin, "version"])
            if rc != 0 or ("sing-box version " + want) not in out.splitlines():
                raise ApiOperationError("新内核无法运行或版本不符")
            if candidate is not None:
                fd, staged_cfg = tempfile.mkstemp(dir=SB_DIR, suffix=".json")
                with os.fdopen(fd, "wb") as f:
                    f.write(candidate)
            rc, out = runs([new_bin, "check", "-c", staged_cfg or cfg])
            if rc != 0:
                raise ApiOperationError("新内核不兼容当前配置（sing-box check 失败），未做任何改动")
            backup_root = os.path.join(SB_DIR, "backup")
            os.makedirs(backup_root, exist_ok=True)
            bdir = tempfile.mkdtemp(prefix="core-" + time.strftime("%Y%m%d-%H%M%S") + "-", dir=backup_root)
            shutil.copy2(SB_BIN, os.path.join(bdir, "sing-box"))
            shutil.copy2(active_cfg, os.path.join(bdir, "sb.json"))
            os.replace(new_bin, SB_BIN)
        finally:
            if staged_cfg and os.path.exists(staged_cfg):
                os.remove(staged_cfg)
            if os.path.exists(new_bin):
                os.remove(new_bin)
        config_changed = False
        try:
            if candidate is not None:
                write(active_cfg, candidate.decode("utf-8"), 0o600)
                config_changed = True
            elif cfg != active_cfg:
                atomic_copy(cfg, active_cfg)
                config_changed = True
            rc, msg = svc_restart("sing-box")
            if rc != 0:
                raise ApiOperationError("重启失败")
            if not all(_sleep_active() for _ in range(3)):
                raise ApiOperationError("启动后未能稳定运行")
        except Exception as e:
            try:
                atomic_copy(os.path.join(bdir, "sing-box"), SB_BIN)
                if config_changed:
                    atomic_copy(os.path.join(bdir, "sb.json"), active_cfg)
            except OSError as restore:
                raise ApiOperationError("恢复旧内核文件失败，备份已保留，请在 VPS 检查") from restore
            rc, _ = svc_restart("sing-box")
            message = "新内核 %s 失败，已恢复为 %s" % (want, old if core_version_allowed(old) else "旧内核文件")
            if rc != 0 or not svc_active("sing-box"):
                message += "。旧服务重启未确认，请检查 sing-box 日志"
            raise ApiOperationError(message) from e
        _keep_backups(backup_root, 10)
        if config_changed:  # 跨越 1.10 兼容模板边界后更新节点分享链接
            share_cmd = os.environ.get("SB_SHARE_CMD")
            if share_cmd or os.path.exists(SB_CMD):
                runs(share_cmd or "cd /root && bash %s --share >/dev/null 2>&1" % SB_CMD, timeout=240, shell=True)
        return {"from": old, "to": _core_installed(), "changed": True, "active": svc_active("sing-box"), "backup": bdir}
    finally:
        CORE_LOCK.release()


def _sleep_active():
    time.sleep(2)
    return svc_active("sing-box")


def write_bytes(path, data):
    tmp = path + ".tmp"
    with open(tmp, "wb") as f:
        f.write(data)
    os.replace(tmp, path)


# ---------------------------------------------------------------- 状态
_VER_CACHE = {}


def sb_version():
    fid = _file_id(SB_BIN)
    if fid is None:
        return ""
    if _VER_CACHE.get("id") != fid:
        _VER_CACHE.update(id=fid, ver=runs([SB_BIN, "version"])[1])
    return _VER_CACHE["ver"]


def core_features(cfg):
    """只返回配置计数，不传送身份、地址、端点标签或凭据。"""
    endpoints = [e for e in cfg.get("endpoints") or [] if isinstance(e, dict)]
    dns = cfg.get("dns")
    servers = dns.get("servers") if isinstance(dns, dict) else []
    counts = {kind: sum(e.get("type") == kind for e in endpoints)
              for kind in ("ikev2-client", "ikev2-server", "masque-client", "tailscale")}
    counts["ikev2-dns"] = sum(isinstance(s, dict) and s.get("type") == "ikev2" for s in servers or [])
    counts["masque-static"] = sum(e.get("type") == "masque-client" and bool(e.get("address")) for e in endpoints)
    for ep in endpoints:
        kind = ep.get("type")
        if kind == "wireguard":
            for peer in ep.get("peers") or []:
                if not isinstance(peer, dict):
                    continue
                for field, name in (("tag", "wg-tagged"), ("allowed_ips", "wg-legacy")):
                    if peer.get(field):
                        counts[name] = counts.get(name, 0) + 1
        if kind == "tailscale" and any(k in ep for k in ("derp_region", "derp_servers", "derp_dialer", "wireguard_dialer", "disable_control_derp_servers")):
            counts["ts-custom"] = counts.get("ts-custom", 0) + 1
        if kind == "masque-client" and "capsule_include_context_id" in ep:
            counts["masque-legacy"] = counts.get("masque-legacy", 0) + 1
    return counts


def status(_p=None):
    cfg = load_sbjson()
    inbounds = [{"type": i.get("type"), "name": PROTO_NAMES.get(i.get("type"), i.get("type")),
                 "tag": i.get("tag"), "port": i.get("listen_port")} for i in cfg.get("inbounds", [])]
    ver = sb_version()
    osname = ""
    m = re.search(r'PRETTY_NAME="?([^"\n]+)', read("/etc/os-release"))
    if m:
        osname = m.group(1)
    mem = {}
    for line in read("/proc/meminfo").splitlines():
        k, _, v = line.partition(":")
        if k in ("MemTotal", "MemAvailable"):
            mem[k] = int(v.split()[0]) * 1024
    up = read("/proc/uptime").split()
    argo = {}
    m = re.search(r"https://([\w.-]+\.trycloudflare\.com)", read(os.path.join(SB_DIR, "argo.log")))
    if m:
        argo["temp"] = m.group(1)
    if read(os.path.join(SB_DIR, "sbargoym.log")).strip():
        argo["fixed"] = read(os.path.join(SB_DIR, "sbargoym.log")).strip()
    return {
        "agent": VERSION, "script_version": script_version(), "hostname": socket.gethostname(), "os": osname,
        "kernel": os.uname().release if hasattr(os, "uname") else "",
        "uptime": int(float(up[0])) if up else 0, "load": read("/proc/loadavg").split()[:3], "mem": mem,
        "installed": bool(cfg), "active": svc_active("sing-box") if cfg else False,
        "version": ver.splitlines()[0].replace("sing-box version ", "") if ver else "",
        "server_ip": read(os.path.join(SB_DIR, "server_ip.log")).strip(),
        "inbounds": inbounds, "argo": argo, "log": log_info(), "last_reset": last_reset(),
        "schedule": cron_get("sbagent.py reset --cron"), "leak": leak_conf(), "time": fmt_ts(time.time()),
        "traffic": traffic_info(cfg), "api": api_public(),
        "core_features": core_features(cfg),
        "core_apis": {"clash_configured": isinstance(configured_clash(cfg), dict),
                      "native_configured": any(isinstance(s, dict) and s.get("type") == "api"
                                               for s in (cfg.get("services") or []))},
    }


# ---------------------------------------------------------------- 加密API
# 报文：{"v":1,"iv":b64,"ct":b64,"z":0|1,"mac":b64}
#   ct  = AES-256-CBC(PKCS7)  (z=1 时明文先 zlib 压缩)
#   mac = HMAC-SHA256(mackey, "v1|" + ("z"|"-") + iv + ct)
#   enckey = SHA256("sbyg-enc:"+token)，mackey = SHA256("sbyg-mac:"+token)
# 请求明文 {"ts","nonce","action","params"}，时间窗 ±300 秒且 nonce 不可重放
# 响应明文 {"ok","data"|"error","rn"(请求nonce),"ts"}
def derive_keys(token):
    t = token.encode()
    return hashlib.sha256(b"sbyg-enc:" + t).digest(), hashlib.sha256(b"sbyg-mac:" + t).digest()


_LIBCRYPTO = None


def _libcrypto():
    """加载系统 libcrypto；失败时返回 None（回退到 openssl 命令）。"""
    global _LIBCRYPTO
    if _LIBCRYPTO is None:
        _LIBCRYPTO = False
        vp, cp, ip = ctypes.c_void_p, ctypes.c_char_p, ctypes.POINTER(ctypes.c_int)
        for name in (os.environ.get("SB_LIBCRYPTO"), ctypes.util.find_library("crypto"), "libcrypto.so.3",
                     "libcrypto.so.1.1", "libcrypto.so.1.0.0", "libcrypto.so"):
            if not name:
                continue
            try:
                lib = ctypes.CDLL(name)
                lib.EVP_CIPHER_CTX_new.restype = vp
                lib.EVP_CIPHER_CTX_free.argtypes = [vp]
                lib.EVP_aes_256_cbc.restype = vp
                for f in ("EVP_EncryptInit_ex", "EVP_DecryptInit_ex"):
                    getattr(lib, f).argtypes = [vp, vp, vp, cp, cp]
                for f in ("EVP_EncryptUpdate", "EVP_DecryptUpdate"):
                    getattr(lib, f).argtypes = [vp, vp, ip, cp, ctypes.c_int]
                for f in ("EVP_EncryptFinal_ex", "EVP_DecryptFinal_ex"):
                    getattr(lib, f).argtypes = [vp, vp, ip]
                _LIBCRYPTO = lib
                break
            except (OSError, AttributeError):
                continue
    return _LIBCRYPTO or None


def _aes_lib(lib, data, key, iv, decrypt):
    ctx = lib.EVP_CIPHER_CTX_new()
    if not ctx:
        raise ValueError("EVP_CIPHER_CTX_new failed")
    try:
        pre = "Decrypt" if decrypt else "Encrypt"
        init, update, final = (getattr(lib, "EVP_%s%s" % (pre, s)) for s in ("Init_ex", "Update", "Final_ex"))
        if init(ctx, lib.EVP_aes_256_cbc(), None, key, iv) != 1:
            raise ValueError("aes init failed")
        buf = ctypes.create_string_buffer(len(data) + 32)
        n1, n2 = ctypes.c_int(0), ctypes.c_int(0)
        if update(ctx, ctypes.addressof(buf), ctypes.byref(n1), data, len(data)) != 1:
            raise ValueError("aes update failed")
        if final(ctx, ctypes.addressof(buf) + n1.value, ctypes.byref(n2)) != 1:
            raise ValueError("aes final failed (bad padding)")
        return buf.raw[:n1.value + n2.value]
    finally:
        lib.EVP_CIPHER_CTX_free(ctx)


def aes_cbc(data, key, iv, decrypt=False):
    lib = _libcrypto()
    if lib is not None:
        return _aes_lib(lib, data, key, iv, decrypt)
    # 回退：openssl 命令（密钥会出现在进程参数中，仅在找不到 libcrypto 时使用）
    cmd = ["openssl", "enc", "-aes-256-cbc", "-K", key.hex(), "-iv", iv.hex()]
    if decrypt:
        cmd.insert(2, "-d")
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    out, err = p.communicate(data, timeout=30)
    if p.returncode != 0:
        raise ValueError("openssl: " + err.decode("utf-8", "replace")[:200])
    return out


def mac_input(iv, ct, z):
    return b"v1|" + (b"z" if z else b"-") + iv + ct


def seal(obj, keys):
    pt = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode()
    z = len(pt) > 512
    if z:
        pt = zlib.compress(pt, 6)
    iv = os.urandom(16)
    ct = aes_cbc(pt, keys[0], iv)
    mac = hmac.new(keys[1], mac_input(iv, ct, z), hashlib.sha256).digest()
    b64 = lambda b: base64.b64encode(b).decode()
    return {"v": 1, "iv": b64(iv), "ct": b64(ct), "z": 1 if z else 0, "mac": b64(mac)}


def unseal(env, keys, max_plaintext=None):
    iv, ct, mac = (base64.b64decode(env[k]) for k in ("iv", "ct", "mac"))
    z = bool(env.get("z"))
    want = hmac.new(keys[1], mac_input(iv, ct, z), hashlib.sha256).digest()
    if env.get("v") != 1 or len(iv) != 16 or not hmac.compare_digest(want, mac):
        raise ValueError("bad mac")
    pt = aes_cbc(ct, keys[0], iv, decrypt=True)
    if z:
        if max_plaintext is None:
            pt = zlib.decompress(pt)
        else:
            decoder = zlib.decompressobj()
            pt = decoder.decompress(pt, max_plaintext + 1)
            if len(pt) > max_plaintext or not decoder.eof or decoder.unused_data:
                raise ValueError("invalid or oversized compressed payload")
    if max_plaintext is not None and len(pt) > max_plaintext:
        raise ValueError("payload too large")
    return json.loads(pt.decode())


# 动作 -> (所需权限, 处理函数)。权限：read 只读查看；links 查看节点/订阅链接；manage 修改与重置；
# upgrade 远程升级脚本/sing-box 内核（仅有的会运行新代码的动作，代码只来自内置仓库地址与 SagerNet 官方发布，需在 VPS 上单独开启）。
# 注意：没有任何动作可以执行任意命令、修改 API 权限/白名单/Token，这些只能在 VPS 上通过 sb 菜单修改，
# 即使 Token 泄露，对方也无法借此控制 VPS 或提升权限。
ACTIONS = {
    "ping": (None, lambda p: {"pong": True, "agent": VERSION, "rev": params_rev()}),
    "status": ("read", status),
    "logs": ("read", query_logs),
    "stats": ("read", query_stats),
    "peers": ("read", query_peers),
    "rawlog": ("read", raw_log),
    "leakcheck": ("read", lambda p: leak_check(False)),
    "traffic": ("read", query_traffic),
    "apilog": ("read", lambda p: api_log_public(p)),
    "links": ("links", get_links),
    "reset": ("manage", lambda p: do_reset(p.get("items") or "all")),
    "restart": ("manage", lambda p: {"rc": svc_restart("sing-box")[0], "active": svc_active("sing-box")}),
    "logon": ("manage", lambda p: set_logging(True)),
    "logoff": ("manage", lambda p: set_logging(False)),
    "clearlog": ("manage", lambda p: clear_log()),
    "logprune": ("manage", prune_log),
    "logpolicy": ("manage", lambda p: log_policy(p or None)),
    "schedule": ("manage", schedule),
    "leakconf": ("manage", lambda p: leak_conf(p or None)),
    "trafficon": ("manage", lambda p: set_traffic(True)),
    "trafficoff": ("manage", lambda p: set_traffic(False)),
    "trafficpurge": ("manage", purge_traffic),
    "trafficconf": ("manage", lambda p: traffic_conf(p or None)),
    "upgrade": ("upgrade", do_upgrade),
    "coreupgrade": ("upgrade", do_core_upgrade),
    "coreversions": ("read", lambda p: core_versions()),
}
PERMS = ("read", "links", "manage")
# upgrade（远程升级，会从仓库下载并运行新代码）必须单独授予，不包含在默认权限中
ALL_PERMS = PERMS + ("upgrade",)


def validate_api_auth(conf):
    if not isinstance(conf.get("token"), str) or not conf["token"].strip():
        raise ValueError("API Token 为空或格式无效")
    allow = conf.get("allow", [])
    if not isinstance(allow, list) or not all(isinstance(net, str) for net in allow):
        raise ValueError("API 白名单配置无效")


def api_permissions(conf):
    """兼容缺少权限字段的旧配置，显式空列表保持禁用权限。"""
    perms = conf.get("perms", PERMS)
    if not isinstance(perms, (list, tuple)) or any(p not in ALL_PERMS for p in perms):
        raise ValueError("API 权限配置无效")
    return list(perms)


def params_rev():
    """节点参数版本：任一分享链接文件变化（重置/改端口/改域名等）即变化，不含链接内容本身。"""
    h = hashlib.sha256()
    for _, fn in LINK_FILES:
        fid = _file_id(os.path.join(SB_DIR, fn))
        h.update(repr(fid[2:] if fid else None).encode())
    return h.hexdigest()[:16]
MUTATING = {name for name, (perm, _) in ACTIONS.items() if perm in ("manage", "upgrade")}
QUIET = {"ping", "status", "logs", "stats", "peers", "rawlog", "traffic", "apilog"}  # 高频只读动作不写审计日志
API_LOG_LOCK = threading.Lock()
API_LOG_MAX_BYTES = 2 * 1024 * 1024


def audit_params(action, params):
    """只保留操作所需的枚举和时间范围，不保存任意文本。"""
    result = {}
    if action in ("reset", "schedule") and "items" in params:
        try:
            result["items"] = sorted(parse_items(params["items"]))
        except (TypeError, ValueError):
            pass
    if action == "schedule" and params.get("mode") in ("off", "daily", "weekly"):
        result["mode"] = params["mode"]
    if action in ("logprune", "trafficpurge"):
        return {k: params[k] for k in ("start", "end", "days") if k in params
                and re.fullmatch(r"[0-9 :.-]{1,24}", str(params[k]))}
    return result


def api_log(entry):
    record = {"schema": 2, "time": fmt_ts(time.time()), "ip": str(entry.get("ip", ""))[:64],
              "action": str(entry.get("action", ""))[:64], "ok": bool(entry.get("ok")),
              "error": str(entry.get("error", ""))[:200]}
    params = entry.get("params")
    if isinstance(params, dict):
        record["params"] = audit_params(record["action"], params)
    line = (json.dumps(record) + "\n").encode("ascii")
    try:
        with API_LOG_LOCK:
            if os.path.exists(API_LOG) and os.path.getsize(API_LOG) + len(line) > API_LOG_MAX_BYTES:
                os.replace(API_LOG, API_LOG + ".1")
            with open(API_LOG, "ab") as f:
                f.write(line)
    except OSError:
        pass


def api_log_read(p):
    n = max(1, min(int(p.get("lines") or 200), 2000))
    try:
        with API_LOG_LOCK:
            data = _log_tail(API_LOG, API_LOG_MAX_BYTES)
    except OSError:
        data = b""
    lines = collections.deque(data.decode("utf-8", "replace").splitlines(), maxlen=n)
    return {"entries": [e for e in (load_json_str(l) for l in reversed(lines)) if isinstance(e, dict)]}


def api_log_public(p):
    """旧日志在本机保留，远程查看时去除未经筛选的参数和异常原文。"""
    result = api_log_read(p)
    for entry in result["entries"]:
        if entry.pop("schema", None) != 2:
            entry.pop("params", None)
            if not isinstance(entry.get("action"), str) or (entry["action"] not in ACTIONS and entry["action"] != "-"):
                entry["action"] = "unknown"
            if entry.get("error"):
                entry["error"] = "历史错误，详情请在 VPS 查看"
    return result


def parse_nets(nets):
    out = []
    for n in nets:
        try:
            out.append(ipaddress.ip_network(n, strict=False))
        except ValueError:
            continue
    return out


def ip_in(ip, nets):
    """nets 可以是字符串或已解析的 ip_network（Api 会缓存解析结果，避免每个请求重复解析）。"""
    try:
        addr = ipaddress.ip_address(norm_ip(ip))
    except ValueError:
        return False
    for n in nets:
        if isinstance(n, str):
            n = parse_nets([n])
            if not n:
                continue
            n = n[0]
        if addr.version == n.version and addr in n:
            return True
    return False


def fail_key(ip):
    """失败计数/封禁的单位：IPv4 按单个地址，IPv6 按 /64（攻击者通常拥有整个 /64，可随意换地址绕过按地址封禁）。"""
    try:
        addr = ipaddress.ip_address(ip)
    except ValueError:
        return ip
    if addr.version == 6:
        return str(ipaddress.ip_network((addr, 64), strict=False))
    return ip


class Api(object):
    BAN_FAILS = 10       # 10 分钟内认证失败次数
    BAN_SECONDS = 3600
    MAX_SOURCES = 10000
    MAX_NONCES = 100000

    def __init__(self, conf):
        self.conf = conf
        validate_api_auth(conf)
        self.keys = derive_keys(conf["token"])
        self.path = conf.get("path") or "/api"
        self.perms = set(api_permissions(conf))
        self.allow = list(conf.get("allow", []))
        self._nets = (None, [])  # (对应的 allow 列表, 预解析的网段)：避免每个请求重复解析白名单
        self.reset_interval = int(conf.get("reset_interval", 600))
        self.nonces = collections.OrderedDict()  # nonce -> 收到时间，按插入顺序即时间顺序
        self.fails = collections.OrderedDict()
        self.banned = collections.OrderedDict()
        self.lock = threading.Lock()

    def permitted_ip(self, ip):
        """白名单与封禁检查，在读取请求体之前进行。"""
        now = time.time()
        key = fail_key(ip)
        with self.lock:
            until = self.banned.get(key)
            if until and until > now:
                return False
            if until:
                del self.banned[key]
        if not self.allow:
            return True
        src, nets = self._nets
        if src is not self.allow:
            nets = parse_nets(self.allow)  # 条目全部无效时 nets 为空 → 全部拒绝（不退化为全部放行）
            self._nets = (self.allow, nets)
        return ip_in(ip, nets)

    def record_fail(self, ip, reason):
        now = time.time()
        key = fail_key(ip)
        with self.lock:
            if key not in self.fails and len(self.fails) >= self.MAX_SOURCES:
                self.fails.popitem(last=False)
            lst = [t for t in self.fails.get(key, []) if now - t < 600] + [now]
            self.fails[key] = lst
            self.fails.move_to_end(key)
            if len(lst) >= self.BAN_FAILS:
                if key not in self.banned and len(self.banned) >= self.MAX_SOURCES:
                    self.banned.popitem(last=False)
                self.banned[key] = now + self.BAN_SECONDS
                self.banned.move_to_end(key)
                self.fails.pop(key, None)
                api_log({"ip": key, "action": "-", "ok": False, "error": "认证失败过多，封禁%d分钟" % (self.BAN_SECONDS // 60)})

    def cleanup(self):
        """由后台线程定期调用：清理过期封禁与失败记录，避免大量不同来源长期占用内存。"""
        now = time.time()
        with self.lock:
            for k in [k for k, v in self.banned.items() if v <= now]:
                del self.banned[k]
            for k in [k for k, v in self.fails.items() if not v or now - v[-1] >= 600]:
                del self.fails[k]

    def check_replay(self, req):
        now = time.time()
        ts = float(req.get("ts", 0))
        nonce = req.get("nonce")
        if (not math.isfinite(ts) or abs(now - ts) > 300 or ts < START_TS - 5 or
                not isinstance(nonce, str) or not 16 <= len(nonce) <= 128):
            raise ValueError("expired")
        with self.lock:
            nonces = self.nonces
            while nonces:  # 按时间顺序，只弹出已过期的，不必每次遍历全部
                k, v = next(iter(nonces.items()))
                if now - v <= 600:
                    break
                del nonces[k]
            if nonce in nonces:
                raise ValueError("replay")
            if len(nonces) >= self.MAX_NONCES:
                raise ValueError("request capacity reached")
            self.nonces[nonce] = now
        return nonce

    def handle(self, body, ip="-"):
        req = unseal(json.loads(body.decode()), self.keys, max_plaintext=2 * 1024 * 1024)
        nonce = self.check_replay(req)
        action = req.get("action")
        if not isinstance(action, str) or len(action) > 64:
            action = ""
        params = req.get("params")
        params = params if isinstance(params, dict) else {}
        try:
            spec = ACTIONS.get(action)
            if spec is None or (spec[0] not in ALL_PERMS and action != "ping"):
                raise ApiInputError("未知操作")
            need, fn = spec
            if need and need not in self.perms:
                raise ApiInputError("权限不足：此 Token 未授予 %s 权限（在 VPS 上运行 sb 选 19 修改）" % need)
            if action in MUTATING:
                with STATE_LOCK:
                    if action == "reset":
                        last = last_reset()
                        left = self.reset_interval - (time.time() - time.mktime(
                            time.strptime(last["time"], "%Y-%m-%d %H:%M:%S"))) if last else 0
                        if left > 0:
                            raise ApiOperationError("重置过于频繁，请 %d 秒后再试（防止被滥用）" % left)
                    data = fn(params)
            else:
                data = fn(params)
            if action == "reset" and "links" not in self.perms and isinstance(data, dict):
                data = {k: data[k] for k in ("items", "active", "rev", "changed") if k in data}
                data["changed"] = {k: True for k in data.get("changed", {})}
            resp = {"ok": True, "data": data}
        except (ApiInputError, ApiOperationError) as e:
            resp = {"ok": False, "error": str(e)}
        except urllib.error.URLError:
            resp = {"ok": False, "error": "网络请求失败，请检查 VPS 到下载源的连接"}
        except (ValueError, TypeError):
            resp = {"ok": False, "error": "参数或配置格式错误，请检查输入和 VPS 配置"}
        except Exception:
            resp = {"ok": False, "error": "操作失败，请在 VPS 检查服务和配置"}
        if action not in QUIET or not resp["ok"]:
            api_log({"ip": ip, "action": action if action in ACTIONS else "unknown", "ok": resp["ok"], "error": resp.get("error", "")[:200],
                     "params": {k: v for k, v in params.items() if k in ("items", "mode", "start", "end", "days")}})
        resp.update(rn=nonce, ts=int(time.time()))
        return json.dumps(seal(resp, self.keys)).encode()


class HeaderReader(io.RawIOBase):
    """在标准 HTTP 缓冲读取器的每次底层读取前执行头部总时限。"""
    def __init__(self, raw, connection, deadline, timeout):
        super().__init__()
        self.raw = raw
        self.connection = connection
        self.deadline = deadline
        self.timeout = timeout

    def readable(self):
        return True

    def readinto(self, buf):
        if self.closed:
            raise ValueError("I/O operation on closed file")
        if self.deadline is not None:
            left = self.deadline - time.monotonic()
            if left <= 0:
                raise TimeoutError("read headers timeout")
            self.connection.settimeout(left if self.timeout is None else min(left, self.timeout))
        return self.raw.readinto(buf)

    def close(self):
        if not self.closed:
            try:
                self.raw.close()
            finally:
                super().close()


class Handler(BaseHTTPRequestHandler):
    timeout = 10
    rbufsize = 0  # 由 HeaderReader 包装标准 SocketIO，再交给 BufferedReader 解析
    HEADER_DEADLINE = 15
    BODY_DEADLINE = 15  # 读取整个请求体的总时限（秒）：防止慢速滴灌占满并发连接
    protocol_version = "HTTP/1.0"
    server_version = "nginx"
    sys_version = ""

    def setup(self):
        super().setup()
        self.header_reader = HeaderReader(self.rfile, self.connection,
                                          time.monotonic() + self.HEADER_DEADLINE, self.timeout)
        self.rfile = io.BufferedReader(self.header_reader)

    def parse_request(self):
        try:
            return super().parse_request()
        finally:
            self.header_reader.deadline = None
            self.connection.settimeout(self.timeout)

    def log_message(self, fmt, *args):
        pass

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        super().end_headers()

    def reply(self, code, body=b"", ctype="text/html"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        try:
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)
        except (ConnectionError, TimeoutError):
            self.close_connection = True

    def do_GET(self):
        self.reply(404, b"<html><body><h1>404 Not Found</h1></body></html>")

    do_HEAD = do_GET

    def read_body(self, n):
        end = time.monotonic() + self.BODY_DEADLINE
        buf = bytearray()
        while len(buf) < n:
            left = end - time.monotonic()
            if left <= 0:
                raise TimeoutError("read body timeout")
            self.connection.settimeout(min(left, 10))
            chunk = self.rfile.read1(min(65536, n - len(buf)))
            if not chunk:
                raise ConnectionError("short body")
            buf.extend(chunk)
        return buf

    def do_POST(self):
        api = self.server.api
        ip = norm_ip(self.client_address[0])
        if not api.permitted_ip(ip):
            return self.do_GET()
        lengths = self.headers.get_all("Content-Length", [])
        if len(lengths) != 1 or self.headers.get_all("Transfer-Encoding"):
            api.record_fail(ip, "framing")
            return self.do_GET()
        try:
            n = int(lengths[0])
        except ValueError:
            n = 0
        if self.path != api.path or n <= 0 or n > 2 * 1024 * 1024:
            api.record_fail(ip, "path")
            return self.do_GET()
        try:
            body = self.read_body(n)
        except Exception as e:
            api.record_fail(ip, str(e))
            return
        try:
            out = api.handle(body, ip)
        except Exception as e:
            api.record_fail(ip, str(e))
            return self.do_GET()
        self.reply(200, out, "application/json")


class Server(socketserver.ThreadingMixIn, HTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    MAX_CONC = 32  # 同时处理的连接上限，超出直接关闭，防止连接洪水耗尽线程与内存

    def __init__(self, *a, **k):
        HTTPServer.__init__(self, *a, **k)
        self._sem = threading.BoundedSemaphore(self.MAX_CONC)

    def process_request(self, request, client_address):
        if not self._sem.acquire(False):
            self.shutdown_request(request)
            return
        try:
            socketserver.ThreadingMixIn.process_request(self, request, client_address)
        except Exception:
            self._sem.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            socketserver.ThreadingMixIn.process_request_thread(self, request, client_address)
        finally:
            self._sem.release()


class Server6(Server):
    address_family = socket.AF_INET6

    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)  # 双栈监听
        HTTPServer.server_bind(self)


def make_server(conf):
    api = Api(conf)
    host = conf.get("listen") or "::"
    port = int(conf["port"])
    srv = None
    if ":" in host:
        try:
            srv = Server6((host, port), Handler)
        except OSError as e:
            if host != "::" or e.errno not in (errno.EAFNOSUPPORT, errno.EPROTONOSUPPORT, errno.EADDRNOTAVAIL):
                raise
            host = "0.0.0.0"
    if srv is None:
        srv = Server((host, port), Handler)
    srv.api = api
    return srv


def serve():
    conf = load_json(API_CONF)
    if not conf or not conf.get("token"):
        sys.exit("未初始化API，请先执行：sbagent.py apiinit")
    global LOG_INDEX, COLLECTOR
    try:
        os.chmod(SB_DIR, 0o700)  # 目录内有 Reality 私钥、API Token 等，禁止其他本地用户读取
    except OSError:
        pass
    srv = make_server(conf)
    migrate_rotation_cron()
    LOG_INDEX = LogIndex()
    if sqlite3 is not None:
        COLLECTOR = TrafficCollector()
        COLLECTOR.start()

    def janitor():
        n = 0
        while True:
            time.sleep(60)
            n += 1
            LOG_INDEX.drop_if_idle()
            srv.api.cleanup()
            try:
                if n % 5 == 0:  # 每5分钟按日志策略轮转/压缩/清理
                    rotate()
                if n % 1440 == 1 and os.path.exists(TRAFFIC_DB):  # 每天按保留天数清理流量记录
                    purge_traffic({"days": traffic_conf().get("retain_days", 90)})
            except Exception as e:
                sys.stderr.write("sbagent janitor: %s\n" % e)
    threading.Thread(target=janitor, daemon=True).start()
    sys.stderr.write("sbagent %s API listening on %s:%s%s\n" % (VERSION, srv.server_address[0],
                                                              srv.server_address[1], srv.api.path))
    srv.serve_forever()


# ---------------------------------------------------------------- API 服务安装
def parse_perms(v):
    perms = [x.strip() for x in (v.split(",") if isinstance(v, str) else v) if x.strip()]
    bad = [x for x in perms if x not in ALL_PERMS]
    if bad or not perms:
        raise ValueError("权限只能是 read,links,manage,upgrade 的组合（至少 read）")
    if "read" not in perms:
        perms.insert(0, "read")
    return [x for x in ALL_PERMS if x in perms]


def parse_allow(v):
    nets = [x.strip() for x in (re.split(r"[\s,，]+", v) if isinstance(v, str) else v) if x.strip()]
    for n in nets:
        try:
            ipaddress.ip_network(n, strict=False)
        except ValueError:
            raise ValueError("白名单格式错误：%s（应为 IP 或 CIDR，如 1.2.3.4 或 1.2.3.0/24）" % n)
    return nets


@serialized
def api_init(port=None, regen=False, perms=None, allow=None, reset_interval=None):
    conf = load_json(API_CONF, None) or {}
    if port:
        port = int(port)
        if not 1 <= port <= 65535:
            raise ValueError("端口需在 1~65535 之间")
        conf["port"] = port
    if not conf.get("port"):
        used = set(inbound_ports())
        conf["port"] = free_port(used)
    if regen or not conf.get("token"):
        conf["token"] = secrets.token_urlsafe(32)
    if perms is not None:
        conf["perms"] = parse_perms(perms)
    if allow is not None:
        conf["allow"] = parse_allow(allow)
    if reset_interval is not None:
        conf["reset_interval"] = max(0, int(reset_interval))
    conf.setdefault("perms", list(PERMS))
    conf.setdefault("allow", [])
    conf.setdefault("reset_interval", 600)
    conf.setdefault("path", "/" + secrets.token_hex(6))
    conf.setdefault("listen", "::")
    write(API_CONF, json.dumps(conf, indent=2), 0o600)
    return conf


def api_restart():
    if is_alpine():
        runs(["rc-service", "sbagent", "restart"])
    elif os.path.exists("/etc/systemd/system/sbagent.service"):
        runs(["systemctl", "restart", "sbagent"])


def api_set(perms=None, allow=None, reset_interval=None):
    """仅限 VPS 本机命令行调用：修改权限/白名单/重置间隔（API 中没有对应动作）。"""
    if not load_json(API_CONF, None):
        raise RuntimeError("API 未安装")
    api_init(perms=perms, allow=allow, reset_interval=reset_interval)
    api_restart()
    return api_info()


def api_public():
    conf = load_json(API_CONF, None)
    if not conf:
        return None
    return {"perms": api_permissions(conf), "allow": conf.get("allow") or [],
            "reset_interval": conf.get("reset_interval", 600)}


def api_install(port=None, regen=False, perms=None, allow=None):
    conf = api_init(port, regen, perms, allow)
    me = os.path.abspath(__file__)
    py = sys.executable or "/usr/bin/python3"
    if is_alpine():
        write("/etc/init.d/sbagent", "#!/sbin/openrc-run\ndescription=\"sing-box-yg api agent\"\n"
              "command=\"%s\"\ncommand_args=\"%s serve\"\ncommand_background=true\n"
              "pidfile=\"/var/run/sbagent.pid\"\ndepend() {\n need net\n}\n" % (py, me), 0o755)
        runs(["rc-update", "add", "sbagent", "default"])
        runs(["rc-service", "sbagent", "restart"])
    else:
        write("/etc/systemd/system/sbagent.service", "[Unit]\nDescription=sing-box-yg api agent\n"
              "After=network.target\n[Service]\nUser=root\nWorkingDirectory=/root\n"
              "ExecStart=%s %s serve\nRestart=always\nRestartSec=5\nUMask=0077\nNoNewPrivileges=yes\nPrivateTmp=yes\n"
              "RestrictSUIDSGID=yes\nLockPersonality=yes\nRestrictRealtime=yes\nProtectClock=yes\nProtectHostname=yes\n"
              "[Install]\nWantedBy=multi-user.target\n"
              % (py, me))
        runs(["systemctl", "daemon-reload"])
        runs(["systemctl", "enable", "sbagent"])
        runs(["systemctl", "restart", "sbagent"])
    return api_info()


def api_uninstall():
    if is_alpine():
        runs(["rc-service", "sbagent", "stop"])
        runs(["rc-update", "del", "sbagent", "default"])
        for f in ("/etc/init.d/sbagent",):
            if os.path.exists(f):
                os.remove(f)
    else:
        runs(["systemctl", "stop", "sbagent"])
        runs(["systemctl", "disable", "sbagent"])
        if os.path.exists("/etc/systemd/system/sbagent.service"):
            os.remove("/etc/systemd/system/sbagent.service")
        runs(["systemctl", "daemon-reload"])
    if os.path.exists(API_CONF):
        os.remove(API_CONF)
    return {"removed": True}


def _public_ip(text):
    try:
        ip = ipaddress.ip_address(text.strip().strip("[]"))
    except ValueError:
        return ""
    return str(ip) if ip.is_global else ""


def detect_public_ip():
    """本机公网IP：Cloudflare trace（直连IP，不依赖DNS）→ 云平台元数据（谷歌云/AWS/Azure 网卡上只有内网IP）。"""
    probes = [("https://1.1.1.1/cdn-cgi/trace", {}), ("https://[2606:4700:4700::1111]/cdn-cgi/trace", {}),
              ("http://169.254.169.254/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip",
               {"Metadata-Flavor": "Google"}),
              ("http://169.254.169.254/metadata/instance/network/interface/0/ipv4/ipAddress/0/publicIpAddress"
               "?api-version=2021-02-01&format=text", {"Metadata": "true"})]
    for url, headers in probes:
        try:
            req = urllib.request.Request(url, headers=dict(headers, **{"User-Agent": "sbagent/" + VERSION}))
            with urllib.request.urlopen(req, timeout=3) as r:
                body = r.read(4096).decode("utf-8", "replace")
        except Exception:
            continue
        m = re.search(r"^ip=(\S+)", body, re.M)
        ip = _public_ip(m.group(1) if m else body)
        if ip:
            return ip
    return ""


def api_diagnose():
    """仅本机读取接入证据，输出可直接分享的脱敏摘要。"""
    stages = []

    def add(label, state, detail, next_step):
        stages.append({"label": label, "state": state, "detail": detail, "next": next_step})

    conf = load_json(API_CONF, None)
    port = None
    try:
        if not isinstance(conf, dict) or not conf.get("token"):
            raise ValueError("missing")
        port = int(conf["port"])
        if not 1 <= port <= 65535:
            raise ValueError("port")
        validate_api_auth(conf)
        perms = api_permissions(conf)
        add("API配置", "pass", "已读取有效配置", "在面板保存对应对接信息后运行接入诊断")
        add("read权限", "pass" if "read" in perms else "warn",
            "已授予read权限" if "read" in perms else "未授予read权限，认证探活仍可用",
            "需要状态查询时在sb菜单19设置read权限")
    except (KeyError, TypeError, ValueError):
        add("API配置", "warn", "配置缺失或无效", "在sb菜单19安装或检查API配置")
    service_state = "unknown"
    if has("systemctl"):
        rc, value = runs(["systemctl", "is-active", "sbagent"], timeout=3)
        if rc == 0 and value == "active":
            service_state = "pass"
        elif value in ("inactive", "failed"):
            service_state = "warn"
    elif has("rc-service"):
        rc, value = runs(["rc-service", "sbagent", "status"], timeout=3)
        if rc == 0 and "started" in value:
            service_state = "pass"
        elif "stopped" in value:
            service_state = "warn"
    add("API服务", service_state,
        {"pass": "服务管理器确认运行中", "warn": "服务管理器报告未运行", "unknown": "未取得服务运行证据"}[service_state],
        "未运行时在sb菜单19重启API，无法查询时在VPS检查服务管理器")
    listening = None
    if port is not None and has("ss"):
        rc, value = runs(["ss", "-H", "-ltn"], timeout=3)
        if rc == 0:
            listening = any(len(fields) >= 4 and fields[3].rsplit(":", 1)[-1] == str(port)
                            for fields in (line.split() for line in value.splitlines()))
    add("TCP监听", "pass" if listening else "warn" if listening is False else "unknown",
        "配置端口存在TCP监听，进程归属尚未核实" if listening else
        "配置端口未见TCP监听" if listening is False else "缺少有效端口配置或ss监听证据",
        "检查API服务后，再核对VPS防火墙与云平台安全组的TCP放行规则")
    synced = None
    if has("timedatectl"):
        rc, value = runs(["timedatectl", "show", "--property=NTPSynchronized", "--value"], timeout=3)
        if rc == 0 and value in ("yes", "no"):
            synced = value == "yes"
    if synced is None and has("chronyc"):
        rc, value = runs(["chronyc", "tracking"], timeout=3)
        if rc == 0 and re.search(r"^Leap status\s*:\s*Normal\s*$", value, re.M):
            synced = True
    add("时钟同步", "pass" if synced else "warn" if synced is False else "unknown",
        "本机时间服务报告已同步" if synced else "本机时间服务尚未报告同步" if synced is False else "未取得可靠的时间同步证据",
        "检查本机NTP同步状态，管理请求要求双方时间差在300秒以内")
    cutoff = time.time() - 3600
    bans = 0
    for entry in api_log_read({"lines": 2000})["entries"]:
        try:
            when = time.mktime(time.strptime(entry.get("time", ""), "%Y-%m-%d %H:%M:%S"))
        except (ValueError, TypeError, OverflowError):
            continue
        if when >= cutoff and entry.get("action") == "-" and not entry.get("ok") and str(entry.get("error", "")).startswith("认证失败过多"):
            bans += 1
    add("近期认证拒绝", "warn" if bans else "unknown",
        "活跃审计尾部近1小时记录%d次认证封禁汇总，普通拒绝和已轮转记录未逐项统计" % bans,
        "远端统一404时核对Token、API路径、IP白名单与系统时间，诊断无法确认单次拒绝原因")
    names = {"pass": "已确认", "warn": "需处理", "unknown": "未知"}
    return {"stages": stages, "summary": "VPS本机接入自检\n" + "\n".join(
        "%s [%s] %s\n下一步 %s" % (s["label"], names[s["state"]], s["detail"], s["next"]) for s in stages)}


def api_info():
    conf = load_json(API_CONF, None)
    if not conf:
        return None
    # 不再回退为主机名：主机名在公网上无法解析，Worker 会连接失败（Stream was cancelled）
    host = _public_ip(read(os.path.join(SB_DIR, "server_ip.log"))) or detect_public_ip() or "请填写服务器公网IP"
    return {"name": socket.gethostname(), "host": host, "port": conf["port"], "path": conf.get("path", "/api"),
            "token": conf["token"], "running": svc_active("sbagent"), "perms": api_permissions(conf),
            "allow": conf.get("allow") or [], "reset_interval": conf.get("reset_interval", 600)}


# ---------------------------------------------------------------- 命令行
def trunc(s, n):
    s = str(s or "")
    return s if len(s) <= n else s[:n - 1] + "…"


def print_logs(res):
    print("日志文件：%s  (%.1f MB)  记录范围：%s ~ %s  匹配/总数：%d/%d" % (
        res["file"], res["size"] / 1048576.0, res["first"], res["last"], res["matched"], res["total"]))
    print("%-19s  %-9s  %-26s  %-44s  %s" % ("时间", "协议", "源IP:端口", "访问目标", "出站/备注"))
    for r in res["records"][::-1]:
        src = ("[%s]" % r["src"] if ":" in r["src"] else r["src"]) + (":" + r["sport"] if r["sport"] else "")
        tgt = rec_target(r) + (" (%s)" % r["net"] if r["net"] == "udp" else "")
        note = r.get("out", "")
        if is_local_ip(r["src"]):
            note += " [Argo/CDN转发]"
        if r.get("err"):
            note += " ✗ " + r["err"]
        print("%-19s  %-9s  %-26s  %-44s  %s" % (r["time"], trunc(r.get("proto"), 9), trunc(src, 26),
                                                trunc(tgt, 44), trunc(note, 80)))


def print_stats(res, mode):
    print("最近 %s 小时：连接 %d 次，失败/探测 %d 次，源IP %d 个，访问目标 %d 个" % (
        res["hours"], res["conns"], res["errors"], res["unique_ips"], res["unique_dests"]))
    if mode in ("ip", "all"):
        print("\n%-40s %7s %6s  %-19s  %-24s %s" % ("源IP", "连接数", "失败", "最近访问", "协议", "常访问目标"))
        for s in res["ips"]:
            tag = " [Argo/CDN]" if s["local"] else ""
            print("%-40s %7d %6d  %-19s  %-24s %s" % (s["ip"] + tag, s["count"], s["err"], s["last"],
                                                       ",".join(s["protos"]),
                                                       trunc(" ".join(h for h, _ in s["top"][:4]), 70)))
    if mode in ("dest", "all"):
        print("\n%-50s %7s %6s  %s" % ("访问目标", "次数", "IP数", "最近访问"))
        for d in res["dests"]:
            print("%-50s %7d %6d  %s" % (trunc(d["host"], 50), d["count"], d["ips"], d["last"]))


def fmt_bytes(n):
    n = float(n or 0)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024 or unit == "TB":
            return ("%d %s" if unit == "B" else "%.2f %s") % (n, unit)
        n /= 1024.0


def print_traffic(res):
    if not res.get("enabled"):
        print("流量统计未开启（菜单 17 中开启）")
    t, m = res["total"], res["matched"]
    print("时间范围：%s ~ %s" % tuple(res["range"] or ("-", "-")))
    print("服务器总流量：上行 %s  下行 %s ；筛选结果：上行 %s  下行 %s  连接 %d" % (
        fmt_bytes(t["up"]), fmt_bytes(t["down"]), fmt_bytes(m["up"]), fmt_bytes(m["down"]), m["conns"]))
    print("\n%-46s %12s %12s %12s %7s" % ("分组", "上行", "下行", "合计", "连接"))
    for r in res["rows"]:
        print("%-46s %12s %12s %12s %7d" % (trunc(r["key"], 46), fmt_bytes(r["up"]), fmt_bytes(r["down"]),
                                             fmt_bytes(r["up"] + r["down"]), r["conns"]))


def main():
    ap = argparse.ArgumentParser(description="sing-box-yg agent %s" % VERSION)
    sp = ap.add_subparsers(dest="cmd")
    p = sp.add_parser("logs", help="查看访问记录")
    p.add_argument("--ip")
    p.add_argument("--q", help="按访问目标/关键字过滤")
    p.add_argument("--proto")
    p.add_argument("--hours", type=float)
    p.add_argument("--limit", type=int, default=50)
    p.add_argument("--err", action="store_true", help="只看失败/探测记录")
    p.add_argument("--json", action="store_true")
    p = sp.add_parser("stats", help="统计源IP与访问目标")
    p.add_argument("--hours", type=float, default=24)
    p.add_argument("--top", type=int, default=30)
    p.add_argument("--by", choices=("ip", "dest", "all"), default="all")
    p.add_argument("--json", action="store_true")
    sp.add_parser("peers", help="当前在线客户端IP")
    p = sp.add_parser("reset", help="重置参数：uuid,path,reality,ports,subtoken,all,full")
    p.add_argument("items", nargs="?", default="all")
    p.add_argument("--cron", action="store_true")
    sp.add_parser("logon")
    sp.add_parser("logoff")
    sp.add_parser("logstatus")
    p = sp.add_parser("rotate")
    p.add_argument("--max-mb", type=float)
    sp.add_parser("clearlog")
    p = sp.add_parser("logpolicy", help="日志策略：单文件上限/归档份数/压缩/保留天数")
    p.add_argument("--max-mb", type=float)
    p.add_argument("--keep", type=int)
    p.add_argument("--compress", choices=("0", "1"))
    p.add_argument("--retain-days", type=int)
    p = sp.add_parser("logprune", help="按时间段删除日志：--start/--end 或 --days")
    p.add_argument("--start")
    p.add_argument("--end")
    p.add_argument("--days", type=float, help="删除 N 天以前的日志")
    p = sp.add_parser("traffic", help="流量统计查询")
    p.add_argument("--by", choices=sorted(TRAFFIC_GROUPS), default="ip")
    p.add_argument("--hours", type=float)
    p.add_argument("--start")
    p.add_argument("--end")
    p.add_argument("--ip")
    p.add_argument("--host")
    p.add_argument("--inbound")
    p.add_argument("--limit", type=int, default=30)
    p.add_argument("--json", action="store_true")
    sp.add_parser("trafficon")
    sp.add_parser("trafficoff")
    p = sp.add_parser("trafficpurge", help="删除流量记录：--start/--end 或 --days")
    p.add_argument("--start")
    p.add_argument("--end")
    p.add_argument("--days", type=float)
    p = sp.add_parser("apiset", help="修改API权限/白名单/重置间隔（仅本机）")
    p.add_argument("--perms", help="read,links,manage 的组合")
    p.add_argument("--allow", help="IP/CIDR，逗号分隔；传空字符串表示不限制")
    p.add_argument("--reset-interval", type=int, help="两次API重置的最小间隔(秒)")
    p = sp.add_parser("apilog", help="API访问审计日志")
    p.add_argument("--lines", type=int, default=50)
    p = sp.add_parser("schedule", help="定时重置：off|daily|weekly")
    p.add_argument("mode", nargs="?")
    p.add_argument("items", nargs="?", default="all")
    p = sp.add_parser("leakconf", help="泄露检测设置")
    p.add_argument("--enabled", choices=("0", "1"))
    p.add_argument("--threshold", type=int)
    p.add_argument("--hours", type=float)
    p.add_argument("--action", choices=("notify", "reset"))
    p.add_argument("--items")
    p = sp.add_parser("leakcheck")
    p.add_argument("--auto", action="store_true")
    sp.add_parser("status")
    p = sp.add_parser("links")
    p.add_argument("--plain", action="store_true")
    sp.add_parser("serve")
    p = sp.add_parser("apiinstall")
    p.add_argument("--port", type=int)
    p.add_argument("--regen", action="store_true")
    p.add_argument("--perms")
    p.add_argument("--allow")
    sp.add_parser("apiuninstall")
    sp.add_parser("upgrade", help="从仓库升级 sb.sh 与 sbagent.py")
    p = sp.add_parser("coreupgrade", help="升级/切换 sing-box 内核：latest | prerelease | 版本号")
    p.add_argument("version", nargs="?", default="latest")
    sp.add_parser("apiinfo")
    sp.add_parser("apidiagnose", help="只读本机接入自检，输出脱敏摘要")
    p = sp.add_parser("warp-preview", help="生成换核前的 WARP 候选配置（仅本机）")
    p.add_argument("source")
    p.add_argument("target")
    p.add_argument("output")
    a = ap.parse_args()
    if a.cmd == "warp-preview":
        result = warp_candidate(a.source, a.target)
        if result is not None:
            write(a.output, result.decode("utf-8"), 0o600)
        return
    out = lambda o: print(json.dumps(o, ensure_ascii=False, indent=2))
    if a.cmd == "logs":
        res = query_logs({"ip": a.ip, "q": a.q, "proto": a.proto, "hours": a.hours, "limit": a.limit, "err": a.err})
        out(res) if a.json else print_logs(res)
    elif a.cmd == "stats":
        res = query_stats({"hours": a.hours, "top": a.top})
        out(res) if a.json else print_stats(res, a.by)
    elif a.cmd == "peers":
        for x in query_peers()["peers"]:
            print("%-40s %-10s 连接数:%d%s" % (x["ip"], x["proto"], x["conns"], " [Argo/CDN]" if x["local"] else ""))
    elif a.cmd == "reset":
        res = do_reset(a.items)
        if not a.cron:
            out({"changed": res["changed"], "backup": res["backup"], "active": res["active"]})
    elif a.cmd == "logon":
        out(set_logging(True))
    elif a.cmd == "logoff":
        out(set_logging(False))
    elif a.cmd == "logstatus":
        out(log_info())
    elif a.cmd == "rotate":
        rotate(a.max_mb)
    elif a.cmd == "clearlog":
        out(clear_log())
    elif a.cmd == "logpolicy":
        p = {"max_mb": a.max_mb, "keep": a.keep, "retain_days": a.retain_days,
             "compress": None if a.compress is None else a.compress == "1"}
        out(log_policy(p if any(v is not None for v in p.values()) else None))
    elif a.cmd == "logprune":
        out(prune_log({"start": a.start, "end": a.end, "days": a.days}))
    elif a.cmd == "traffic":
        res = query_traffic({"group": a.by, "hours": a.hours, "start": a.start, "end": a.end, "ip": a.ip,
                             "host": a.host, "inbound": a.inbound, "limit": a.limit})
        out(res) if a.json else print_traffic(res)
    elif a.cmd == "trafficon":
        out(set_traffic(True))
    elif a.cmd == "trafficoff":
        out(set_traffic(False))
    elif a.cmd == "trafficpurge":
        out(purge_traffic({"start": a.start, "end": a.end, "days": a.days}))
    elif a.cmd == "apiset":
        out(api_set(a.perms, a.allow, a.reset_interval))
    elif a.cmd == "apilog":
        for e in api_log_read({"lines": a.lines})["entries"]:
            print("%s  %-40s %-12s %s %s" % (e.get("time"), e.get("ip"), e.get("action"),
                                            "✔" if e.get("ok") else "✘", e.get("error") or ""))
    elif a.cmd == "schedule":
        out(schedule({"mode": a.mode, "items": a.items} if a.mode else {}))
    elif a.cmd == "leakconf":
        p = {k: getattr(a, k) for k in ("threshold", "hours", "action", "items") if getattr(a, k) is not None}
        if a.enabled is not None:
            p["enabled"] = a.enabled == "1"
        out(leak_conf(p or None))
    elif a.cmd == "leakcheck":
        out(leak_check(a.auto))
    elif a.cmd == "status":
        out(status())
    elif a.cmd == "links":
        res = get_links()
        if not a.plain:
            return out(res)
        for x in res["links"] + res["subs"]:
            print("【%s】" % x["name"])
            print(x["link"] + "\n")
    elif a.cmd == "serve":
        serve()
    elif a.cmd == "apiinstall":
        out(api_install(a.port, a.regen, a.perms, a.allow))
    elif a.cmd == "upgrade":
        out(do_upgrade())
    elif a.cmd == "coreupgrade":
        out(do_core_upgrade({"version": a.version}))
    elif a.cmd == "apiuninstall":
        out(api_uninstall())
    elif a.cmd == "apiinfo":
        out(api_info())
    elif a.cmd == "apidiagnose":
        print(api_diagnose()["summary"])
    else:
        ap.print_help()


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, ValueError) as e:
        sys.exit("错误：%s" % e)
