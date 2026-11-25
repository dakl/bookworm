def utf16_length(text: str) -> int:
    """The length Swift sees, so that offsets mean the same on both sides."""
    return len(text.encode("utf-16-le")) // 2
