"""
Точка входа контейнера TRASSIR Monitor.

Роли (первый аргумент): web | telegram | mail.
Настройки берутся из переменных окружения и переносятся туда, где их
читает приложение: config.ini (Telegram-бот) и таблицы SQLite
(settings, mail_settings, telegram_chats, mail_recipients).
Пустая переменная = не трогать (значение остаётся из веб-интерфейса).
"""
import os
import secrets
import signal
import sqlite3
import subprocess
import sys
import time
from configparser import ConfigParser

BASE = "/opt/trassir-monitor"
DB = os.path.join(BASE, "data", "trassir.db")
CFG = os.path.join(BASE, "config.ini")


def env(name, default=""):
    return os.environ.get(name, default).strip()


def log(msg):
    print(f"[entrypoint] {msg}", flush=True)


def write_telegram_ini():
    token = env("TG_TOKEN")
    if not token:
        return
    cfg = ConfigParser()
    cfg["telegram"] = {
        "token": token,
        "proxy": env("TG_PROXY"),
        "monitor_url": env("TG_MONITOR_URL"),
    }
    fd = os.open(CFG, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        cfg.write(f)
    log("config.ini (Telegram) записан из TG_*")


def wait_db(timeout=120):
    """Ждём, пока веб-приложение создаст схему (init_db при старте)."""
    end = time.time() + timeout
    while time.time() < end:
        try:
            con = sqlite3.connect(DB, timeout=5)
            ok = con.execute(
                "SELECT count(*) FROM sqlite_master WHERE type='table' "
                "AND name IN ('settings','mail_settings','telegram_chats','mail_recipients','telegram_settings')"
            ).fetchone()[0] == 5
            con.close()
            if ok:
                return True
        except sqlite3.Error:
            pass
        time.sleep(1)
    return False


def seed_db():
    from werkzeug.security import check_password_hash, generate_password_hash
    con = sqlite3.connect(DB, timeout=10)
    put = lambda table, k, v: con.execute(
        f"INSERT OR REPLACE INTO {table} (key, value) VALUES (?, ?)", (k, v))

    pw = env("TM_ADMIN_PASSWORD")
    row = con.execute("SELECT value FROM settings WHERE key='admin_password'").fetchone()
    if pw:
        put("settings", "admin_password", generate_password_hash(pw))
        log("пароль администратора задан из TM_ADMIN_PASSWORD")
    elif row and check_password_hash(row[0], "admin"):
        # не оставляем стандартный пароль "admin" открытым в сети
        pw = secrets.token_urlsafe(12)
        put("settings", "admin_password", generate_password_hash(pw))
        log(f"СГЕНЕРИРОВАН пароль администратора: {pw}  (смените в /settings или задайте TM_ADMIN_PASSWORD)")

    for var, key in (("TM_POLL_INTERVAL", "poll_interval"), ("TM_RETENTION_DAYS", "retention_days"),
                     ("TM_CPU_WARNING", "cpu_warning"), ("TM_CPU_CRITICAL", "cpu_critical"),
                     ("TM_ARCHIVE_WARNING_DAYS", "archive_warning_days"),
                     ("TM_ARCHIVE_CRITICAL_DAYS", "archive_critical_days")):
        if env(var):
            put("settings", key, env(var))

    for var, key in (("SMTP_SERVER", "smtp_server"), ("SMTP_PORT", "smtp_port"),
                     ("SMTP_USER", "smtp_user"), ("SMTP_PASS", "smtp_pass"),
                     ("SMTP_FROM", "from_addr"), ("MAIL_ENABLED", "enabled")):
        if env(var):
            put("mail_settings", key, env(var))
    # способ отправки в Telegram: свой relay/worker и/или прокси (как в /settings)
    if env("TG_API_BASE"):
        put("telegram_settings", "api_base", env("TG_API_BASE").rstrip("/"))
        put("telegram_settings", "proxy_url", "")
    if env("TG_API_KEY"):
        put("telegram_settings", "api_key", env("TG_API_KEY"))
    for addr in filter(None, (a.strip() for a in env("MAIL_TO").split(","))):
        con.execute("INSERT OR IGNORE INTO mail_recipients (email) VALUES (?)", (addr,))
    for chat in filter(None, (c.strip() for c in env("TG_CHAT_IDS").split(","))):
        con.execute("INSERT OR IGNORE INTO telegram_chats (chat_id) VALUES (?)", (chat,))
    con.commit()
    con.close()
    log("настройки из окружения применены")


def run_web():
    proc = subprocess.Popen(["gunicorn", "--config", f"{BASE}/gunicorn.conf.py", "app.app:app"], cwd=BASE)
    for s in (signal.SIGTERM, signal.SIGINT):
        signal.signal(s, lambda n, f: proc.send_signal(n))
    if wait_db():
        try:
            seed_db()
        except Exception as e:  # приложение работает и без этого
            log(f"не удалось применить настройки из окружения: {e}")
    else:
        log("база не появилась за 120 с — настройки из окружения не применены")
    sys.exit(proc.wait())


def run_bot(script):
    if not wait_db(300):
        log("нет базы — запустите сервис web")
        sys.exit(1)
    os.chdir(BASE)
    os.execvp("python3", ["python3", f"{BASE}/app/{script}"])


def main():
    role = (sys.argv[1] if len(sys.argv) > 1 else env("TM_ROLE", "web")).lower()
    # пустой TZ= (из .env) glibc понимает как UTC; без TZ берётся /etc/localtime хоста
    if "TZ" in os.environ and not os.environ["TZ"].strip():
        del os.environ["TZ"]
        time.tzset()
    os.umask(0o027)
    write_telegram_ini()
    if role == "web":
        run_web()
    elif role == "telegram":
        if not env("TG_TOKEN"):
            log("TG_TOKEN не задан")
            sys.exit(1)
        run_bot("tg_bot.py")
    elif role == "mail":
        run_bot("mail_bot.py")
    else:
        os.execvp(sys.argv[1], sys.argv[1:])


if __name__ == "__main__":
    main()
