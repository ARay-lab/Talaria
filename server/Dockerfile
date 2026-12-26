FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    TALARIA_HOST=0.0.0.0 \
    TALARIA_PORT=8765 \
    TALARIA_DB_PATH=/data/talaria.db \
    TALARIA_ATTACHMENTS_DIR=/data/attachments

WORKDIR /srv/talaria

COPY pyproject.toml ./
COPY src ./src
RUN pip install --no-cache-dir .

RUN mkdir -p /data/attachments
VOLUME ["/data"]
EXPOSE 8765

CMD ["uvicorn", "talaria_server.main:app", "--host", "0.0.0.0", "--port", "8765"]
