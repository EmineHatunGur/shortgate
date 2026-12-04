FROM python:3.13-slim AS builder
ENV PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /build
COPY requirements.txt .
RUN pip install --prefix=/install -r requirements.txt

FROM python:3.13-slim
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
ARG APT_REFRESH=unset
RUN apt-get update \
 && apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/*
# Kullanıcı ve grup ID'leri sabit: USER satırı sayısal olabilsin
RUN groupadd --system --gid 10001 app \
 && useradd --system --create-home --uid 10001 --gid app app
WORKDIR /app
COPY --from=builder /install /usr/local
COPY --chown=app:app . .
RUN python -m pip uninstall -y pip
# Sayısal UID:GID; çalıştıran sistem (ör. Kubernetes runAsNonRoot) root olmadığını doğrulayabilir
USER 10001:10001
EXPOSE 8000
CMD ["gunicorn", "core.wsgi:application", "--bind", "0.0.0.0:8000", "--workers", "2"]
