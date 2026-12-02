import pytest
from django.http import Http404

from shortener.utils import ALPHABET, CODE_LENGTH, generate_code, is_allowed_url, safe_redirect


def test_default_length():
    assert len(generate_code()) == CODE_LENGTH


def test_custom_length():
    assert len(generate_code(12)) == 12


def test_only_uses_allowed_alphabet():
    assert set(generate_code(500)) <= set(ALPHABET)


def test_codes_differ():
    codes = {generate_code() for _ in range(100)}
    assert len(codes) == 100


@pytest.mark.parametrize("url", ["https://example.com", "http://example.com/a?b=1"])
def test_safe_redirect_allows_http_and_https(url):
    response = safe_redirect(url)

    assert response.status_code == 302
    assert response["Location"] == url


@pytest.mark.parametrize(
    "url",
    ["javascript:alert(1)", "ftp://example.com", "http:///nohost", "//evil.com"],
)
def test_safe_redirect_rejects_other_targets(url):
    assert not is_allowed_url(url)
    with pytest.raises(Http404):
        safe_redirect(url)
