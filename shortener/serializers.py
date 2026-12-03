from rest_framework import serializers

from .utils import is_allowed_url


class ShortenSerializer(serializers.Serializer):
    url = serializers.URLField(max_length=2048)

    def validate_url(self, value: str) -> str:
        if not is_allowed_url(value):
            raise serializers.ValidationError("Only http and https URLs are allowed.")
        return value
