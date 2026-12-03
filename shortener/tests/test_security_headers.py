import pytest

from shortener.models import Link


def test_security_headers_on_health(client):
    response = client.get("/health")

    assert "default-src 'none'" in response["Content-Security-Policy"]
    assert response["Cross-Origin-Resource-Policy"] == "same-origin"
    assert "camera=()" in response["Permissions-Policy"]


@pytest.mark.django_db
def test_redirect_is_not_cacheable(client):
    link = Link.objects.create(original_url="https://example.com", code="cache01")

    response = client.get(f"/{link.code}")

    assert response.status_code == 302
    assert "no-store" in response["Cache-Control"]


def test_api_does_not_serve_html(client):
    response = client.get("/api/shorten", HTTP_ACCEPT="text/html")

    assert "text/html" not in response.get("Content-Type", "")


def test_admin_is_not_exposed(client):
    response = client.get("/admin/")

    assert response.status_code == 404
