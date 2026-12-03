class SecurityHeadersMiddleware:
    """JSON API için sıkı güvenlik başlıkları ekler.

    Uygulama HTML sunmadığı için CSP her şeyi yasaklayabilir; HTML dönen
    tek yer Django'nun hata sayfaları.
    """

    CSP = "default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
    PERMISSIONS_POLICY = "camera=(), microphone=(), geolocation=(), payment=(), usb=()"

    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        response = self.get_response(request)
        response.setdefault("Content-Security-Policy", self.CSP)
        response.setdefault("Permissions-Policy", self.PERMISSIONS_POLICY)
        response.setdefault("Cross-Origin-Resource-Policy", "same-origin")
        return response
