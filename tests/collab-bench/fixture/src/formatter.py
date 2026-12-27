def format_currency(cents: int) -> str:
    """Format integer cents into a display currency string."""
    sign = "-" if cents < 0 else ""
    abs_cents = abs(cents)
    return f"{sign}${abs_cents // 100}.{abs_cents % 100:02d}"
