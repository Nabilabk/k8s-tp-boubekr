FROM python:3.12-slim
RUN pip install --no-cache-dir flask gunicorn "psycopg[binary]"
WORKDIR /app
COPY app.py .
USER 1000
CMD ["gunicorn", "-b", "0.0.0.0:8000", "app:app"]
