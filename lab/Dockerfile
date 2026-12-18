FROM python:3.12-slim
WORKDIR /service
COPY lab/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt && mkdir /data && chown 10001 /data
COPY lab/*.py lab/
COPY lab/static lab/static
USER 10001:10001
ENV POCKET_DATA=/data PYTHONDONTWRITEBYTECODE=1
CMD ["uvicorn","lab.app:app","--host","0.0.0.0","--port","8266","--workers","1","--no-access-log"]
