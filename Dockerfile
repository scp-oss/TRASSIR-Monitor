# TRASSIR Monitor — образ без nginx/systemd: gunicorn (gevent-websocket)
# сам отдаёт страницы, /static и WebSocket. Код приложения собирается из
# heredoc-блоков установщиков — единственного исходника проекта.

FROM python:3.12-slim AS src
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends curl ca-certificates >/dev/null \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /build
COPY install-trassir-monitor.sh install-telegram-notifier.sh install-mail-notifier.sh ./
COPY docker/extract.py ./
RUN python3 extract.py /build /out \
 && python3 -m py_compile /out/opt/trassir-monitor/app/*.py
# статика — те же версии, что качает установщик
RUN set -e; S=/out/opt/trassir-monitor/static; mkdir -p $S/fonts; \
    dl() { curl -fsSL --retry 3 -o "$2" "$1"; }; \
    dl https://cdnjs.cloudflare.com/ajax/libs/socket.io/4.5.0/socket.io.min.js        $S/socket.io.min.js; \
    dl https://cdn.jsdelivr.net/npm/bootstrap@5.1.3/dist/css/bootstrap.min.css        $S/bootstrap.min.css; \
    dl https://cdn.jsdelivr.net/npm/bootstrap@5.1.3/dist/js/bootstrap.bundle.min.js   $S/bootstrap.bundle.min.js; \
    dl https://cdn.jsdelivr.net/npm/chart.js@3.9.1/dist/chart.min.js                  $S/chart.min.js; \
    dl https://cdn.jsdelivr.net/npm/bootstrap-icons@1.8.0/font/bootstrap-icons.css    $S/bi.css; \
    dl https://cdn.jsdelivr.net/npm/bootstrap-icons@1.8.0/font/fonts/bootstrap-icons.woff2 $S/fonts/bootstrap-icons.woff2; \
    dl https://cdn.jsdelivr.net/npm/bootstrap-icons@1.8.0/font/fonts/bootstrap-icons.woff  $S/fonts/bootstrap-icons.woff; \
    { printf '@font-face {\n  font-family: "bootstrap-icons";\n  src: url("/static/fonts/bootstrap-icons.woff2") format("woff2"),\n       url("/static/fonts/bootstrap-icons.woff") format("woff");\n}\n'; \
      awk '/^@font-face/{s=1} s&&/\}/{s=0;next} !s' $S/bi.css; } > $S/bootstrap-icons.css; rm $S/bi.css

FROM python:3.12-slim
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1 TZ=Europe/Moscow
COPY docker/requirements.txt /tmp/requirements.txt
RUN pip install -U pip && pip install -r /tmp/requirements.txt && rm /tmp/requirements.txt \
 && useradd -r -u 10001 -d /opt/trassir-monitor -s /usr/sbin/nologin tm
COPY --from=src /out/ /
COPY docker/entrypoint.py docker/gunicorn.conf.py /opt/trassir-monitor/
# Flask ищет /static рядом с модулем (app/static) — указываем на общую папку
RUN ln -s ../static /opt/trassir-monitor/app/static \
 && mkdir -p /opt/trassir-monitor/data /opt/trassir-monitor/logs \
 && chown -R tm:tm /opt/trassir-monitor/data /opt/trassir-monitor/logs \
 && ln -s /tmp/config.ini /opt/trassir-monitor/config.ini
WORKDIR /opt/trassir-monitor
USER tm
VOLUME ["/opt/trassir-monitor/data"]
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=40s \
  CMD python3 -c "import os,sys,urllib.request; r=os.environ.get('TM_ROLE','web'); sys.exit(0) if r!='web' else urllib.request.urlopen('http://127.0.0.1:8080/login',timeout=4)" || exit 1
ENTRYPOINT ["python3", "/opt/trassir-monitor/entrypoint.py"]
CMD ["web"]
