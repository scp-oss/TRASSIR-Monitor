import os
bind = f"0.0.0.0:{os.environ.get('TM_PORT', '8080')}"
worker_class = "geventwebsocket.gunicorn.workers.GeventWebSocketWorker"
workers = 1          # планировщик живёт в процессе приложения — второй воркер его задвоит
timeout = 120
keepalive = 5
loglevel = os.environ.get("TM_LOG_LEVEL", "info")
accesslog = "-" if os.environ.get("TM_ACCESS_LOG", "0") == "1" else None
errorlog = "-"
forwarded_allow_ips = os.environ.get("TM_TRUSTED_PROXIES", "127.0.0.1")
