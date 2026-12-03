import secrets
import string
from urllib.parse import urlparse

from django.http import Http404, HttpResponseRedirect

ALPHABET = string.ascii_letters + string.digits
CODE_LENGTH = 7
ALLOWED_SCHEMES = frozenset({"http", "https"})


def generate_code(length: int = CODE_LENGTH) -> str:
    return "".join(secrets.choice(ALPHABET) for _ in range(length))


def is_allowed_url(url: str) -> bool:
    parsed = urlparse(url)
    return parsed.scheme in ALLOWED_SCHEMES and bool(parsed.netloc)


def safe_redirect(url: str) -> HttpResponseRedirect:
    if not is_allowed_url(url):
        raise Http404("Invalid redirect target")
    return HttpResponseRedirect(url)
