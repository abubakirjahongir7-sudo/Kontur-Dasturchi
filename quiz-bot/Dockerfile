FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    DB_PATH=/data/quiz.db

WORKDIR /app
COPY requirements.txt .
RUN pip install -r requirements.txt
COPY bot.py questions.json ./

VOLUME ["/data"]
CMD ["python", "bot.py"]
