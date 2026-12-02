from django.http import Http404, HttpResponsePermanentRedirect, HttpResponseRedirect
from django.shortcuts import redirect


def is_allowed_url(url):
    return url.startswith(("http://", "https://"))


def safe_redirect(url):
    if not is_allowed_url(url):
        raise Http404("Invalid redirect target")
    # ok: shortgate-unvalidated-redirect
    return HttpResponseRedirect(url)


def guarded_redirect_any_name(url):
    if not is_allowed_url(url):
        raise ValueError("bad target")
    # ok: shortgate-unvalidated-redirect
    return redirect(url)


def fake_safe_redirect_without_check(url):
    # ruleid: shortgate-unvalidated-redirect
    return HttpResponseRedirect(url)


def guard_on_other_value(url, other):
    if not is_allowed_url(other):
        raise ValueError("bad target")
    # ruleid: shortgate-unvalidated-redirect
    return HttpResponseRedirect(url)


def view_with_attribute(link):
    # ruleid: shortgate-unvalidated-redirect
    return HttpResponsePermanentRedirect(link.original_url)


def view_with_shortcut(target):
    # ruleid: shortgate-unvalidated-redirect
    return redirect(target)


def literal_redirect():
    # ok: shortgate-unvalidated-redirect
    return HttpResponseRedirect("/health")
