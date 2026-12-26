"""ISO-3166 alpha-2 country canonicalization + EN/RU display names.

Shared by the HTTP layer (``main.py``) and the community store
(``community.py``) so a country bucket is the same uppercase code whatever
case the client sent, and every screen shows the same localized name for it.

Leaf module — imports nothing from the app, so both ``main`` and
``community`` can depend on it without an import cycle.
"""
from __future__ import annotations

# ISO alpha-2 -> (English name, Russian name). Covers every country
# ``popular_plants.BY_REGION`` curates plus the ones clients most often
# resolve to, so the Home carousel title is a localized name, not a bare code.
COUNTRY_NAMES: dict[str, tuple[str, str]] = {
    "AR": ("Argentina", "Аргентина"),
    "AU": ("Australia", "Австралия"),
    "AT": ("Austria", "Австрия"),
    "BE": ("Belgium", "Бельгия"),
    "BR": ("Brazil", "Бразилия"),
    "BG": ("Bulgaria", "Болгария"),
    "CA": ("Canada", "Канада"),
    "CN": ("China", "Китай"),
    "HR": ("Croatia", "Хорватия"),
    "CZ": ("Czechia", "Чехия"),
    "DK": ("Denmark", "Дания"),
    "FI": ("Finland", "Финляндия"),
    "FR": ("France", "Франция"),
    "DE": ("Germany", "Германия"),
    "GR": ("Greece", "Греция"),
    "HU": ("Hungary", "Венгрия"),
    "IN": ("India", "Индия"),
    "ID": ("Indonesia", "Индонезия"),
    "IE": ("Ireland", "Ирландия"),
    "IL": ("Israel", "Израиль"),
    "IT": ("Italy", "Италия"),
    "JP": ("Japan", "Япония"),
    "KZ": ("Kazakhstan", "Казахстан"),
    "MX": ("Mexico", "Мексика"),
    "NL": ("Netherlands", "Нидерланды"),
    "NZ": ("New Zealand", "Новая Зеландия"),
    "NO": ("Norway", "Норвегия"),
    "PL": ("Poland", "Польша"),
    "PT": ("Portugal", "Португалия"),
    "RO": ("Romania", "Румыния"),
    "RU": ("Russia", "Россия"),
    "RS": ("Serbia", "Сербия"),
    "SG": ("Singapore", "Сингапур"),
    "SK": ("Slovakia", "Словакия"),
    "ZA": ("South Africa", "ЮАР"),
    "KR": ("South Korea", "Южная Корея"),
    "ES": ("Spain", "Испания"),
    "SE": ("Sweden", "Швеция"),
    "CH": ("Switzerland", "Швейцария"),
    "TR": ("Turkey", "Турция"),
    "UA": ("Ukraine", "Украина"),
    "AE": ("United Arab Emirates", "ОАЭ"),
    "GB": ("United Kingdom", "Великобритания"),
    "US": ("United States", "США"),
    "VN": ("Vietnam", "Вьетнам"),
}

def to_iso_alpha2(raw: str | None) -> str:
    """Canonicalize a country code to uppercase ISO-3166 alpha-2.

    Clients send the two-letter code (``"ru"`` / ``"RU"``). Anything else
    passes through trimmed, so it still buckets consistently by its own
    string; empty in -> empty out.
    """
    s = (raw or "").strip()
    if len(s) == 2 and s.isalpha():
        return s.upper()
    return s
