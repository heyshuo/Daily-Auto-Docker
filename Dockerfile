FROM python:3.11-slim

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    TZ=Asia/Shanghai \
    WB_STATE_DIR=/data

RUN apt-get update \
    && apt-get install -y --no-install-recommends tzdata ca-certificates \
    && ln -snf /usr/share/zoneinfo/$TZ /etc/localtime \
    && echo $TZ > /etc/timezone \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# 上游把 WorkBuddy 脚本收进了 platforms/workbuddy/
COPY platforms/workbuddy/requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r /app/requirements.txt

# daily.py 依赖同目录的 credit_runtime，两个一起拷进 /app，entrypoint 路径不变
COPY platforms/workbuddy/daily.py platforms/workbuddy/credit_runtime.py /app/
COPY docker-entrypoint.sh /app/docker-entrypoint.sh
RUN chmod +x /app/docker-entrypoint.sh

RUN useradd --create-home --uid 1000 app \
    && mkdir -p /data \
    && chown -R app:app /app /data

USER app

ENTRYPOINT ["/app/docker-entrypoint.sh"]
