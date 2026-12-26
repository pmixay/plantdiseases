"""Give the iPhone app Android's own texts, colours and vector drawables, by their names.

    python3 ios/android_resources.py <output directory>

writes `AndroidStrings.json` (every string, plural and string array, English and Russian,
with Android's resource text rules already applied) and `Android.xcassets` (one colour set
`color_<name>` per colour of colors.xml with its night value, one image set per vector
drawable converted to SVG). Standard library only, deterministic, and loud: anything it
cannot convert stops the run with a message that names the resource.
"""
import json
import re
import shutil
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

RES = Path(__file__).resolve().parents[1] / "android/app/src/main/res"
ANDROID = "{http://schemas.android.com/apk/res/android}"
AAPT = "{http://schemas.android.com/aapt}"
# Drawables left out on purpose: the launcher icon belongs to Android's adaptive icon.
LEFT_OUT = {"ic_launcher_foreground"}
INFO = {"author": "xcode", "version": 1}


class ResourceError(Exception):
    pass


# ---------------------------------------------------------------- strings

SIMPLE_ESCAPES = {"n": "\n", "t": "\t"}


def decode_text(raw, where):
    """aapt's text rules: quotes, whitespace collapsing, then backslash escapes."""
    out = []  # (character, protected from trimming and collapsing)
    quoted = False
    i = 0
    while i < len(raw):
        c = raw[i]
        if c == "\\":
            i += 1
            if i >= len(raw):
                raise ResourceError(f"{where}: text ends with a lone backslash")
            e = raw[i]
            if e == "u":
                digits = raw[i + 1 : i + 5]
                if not re.fullmatch(r"[0-9a-fA-F]{4}", digits):
                    raise ResourceError(f"{where}: bad \\u escape")
                out.append((chr(int(digits, 16)), True))
                i += 4
            else:
                out.append((SIMPLE_ESCAPES.get(e, e), True))
        elif c == '"':
            quoted = not quoted
        elif c.isspace() and not quoted:
            if not (out and out[-1][0] == " " and not out[-1][1]):
                out.append((" ", False))
        else:
            out.append((c, quoted))
        i += 1
    while out and out[0][0] == " " and not out[0][1]:
        out.pop(0)
    while out and out[-1][0] == " " and not out[-1][1]:
        out.pop()
    return "".join(c for c, _ in out)


def raw_text(element):
    """The text of an element with inline markup dropped (xliff:g, b, i, u, CDATA)."""
    return "".join(element.itertext())


def parse_folder(folder):
    """-> strings, plurals, arrays (undecoded texts), translatable=false names."""
    strings, plurals, arrays, fixed = {}, {}, {}, set()
    for path in sorted((RES / folder).glob("*.xml")):
        try:
            root = ET.parse(path).getroot()
        except ET.ParseError as error:
            raise ResourceError(f"{path.name}: {error}") from error
        for e in root:
            name = e.get("name")
            if e.tag == "string":
                table, value = strings, raw_text(e)
                if e.get("translatable") == "false":
                    fixed.add(name)
            elif e.tag == "plurals":
                table = plurals
                value = {i.get("quantity"): raw_text(i) for i in e.findall("item")}
                if not value:
                    raise ResourceError(f"{folder}/{path.name}: plurals {name} has no items")
            elif e.tag == "string-array":
                table, value = arrays, [raw_text(i) for i in e.findall("item")]
            else:
                continue
            if name in table:
                raise ResourceError(f"{folder}/{path.name}: {e.tag} {name} is defined twice")
            table[name] = value
    return strings, plurals, arrays, fixed


def resolve(value, table, fallback, where, seen=()):
    """Decode a text; a value that is exactly @string/other becomes that string."""
    stripped = value.strip()
    match = re.fullmatch(r"@string/(\w+)", stripped)
    if not match:
        return decode_text(value, where)
    target = match[1]
    if target in seen:
        raise ResourceError(f"{where}: @string/{target} refers to itself")
    if target in table:
        return resolve(table[target], table, fallback, f"string {target}", seen + (target,))
    if target in fallback:
        return resolve(fallback[target], fallback, fallback, f"string {target}", seen + (target,))
    raise ResourceError(f"{where}: @string/{target} does not exist")


def build_strings():
    en = parse_folder("values")
    ru = parse_folder("values-ru")
    extra = [
        f"{kind} {name}"
        for kind, a, b in zip(("string", "plurals", "string-array"), en[:3], ru[:3])
        for name in sorted(set(b) - set(a))
    ]
    if extra:
        raise ResourceError("only in values-ru: " + ", ".join(extra))
    result, fallen = {}, {"fixed": 0, "missing": []}
    for lang, own, base in (("en", en, en), ("ru", ru, en)):
        strings, plurals, arrays = {}, {}, {}
        for name in sorted(base[0]):
            if name in own[0]:
                strings[name] = resolve(own[0][name], own[0], base[0], f"string {name}")
            else:
                strings[name] = resolve(base[0][name], base[0], base[0], f"string {name}")
                if name in base[3]:
                    fallen["fixed"] += 1
                else:
                    fallen["missing"].append(name)
        for name in sorted(base[1]):
            source = own[1].get(name, base[1][name])
            plurals[name] = {
                q: resolve(t, own[0], base[0], f"plurals {name}/{q}")
                for q, t in sorted(source.items())
            }
        for name in sorted(base[2]):
            source = own[2].get(name, base[2][name])
            arrays[name] = [
                resolve(t, own[0], base[0], f"string-array {name}[{n}]")
                for n, t in enumerate(source)
            ]
        result[lang] = {"strings": strings, "plurals": plurals, "arrays": arrays}
    return result, fallen


# ---------------------------------------------------------------- colours

ANDROID_COLORS = {
    "white": (255, 255, 255, 255),
    "black": (0, 0, 0, 255),
    "transparent": (0, 0, 0, 0),
}


def parse_hex(value, where):
    match = re.fullmatch(r"#([0-9a-fA-F]+)", value.strip())
    if not match or len(match[1]) not in (3, 4, 6, 8):
        raise ResourceError(f"{where}: not a colour: {value!r}")
    h = match[1]
    if len(h) in (3, 4):
        h = "".join(c * 2 for c in h)
    if len(h) == 6:
        h = "ff" + h
    a, r, g, b = (int(h[i : i + 2], 16) for i in (0, 2, 4, 6))
    return (r, g, b, a)


def read_colors(folder):
    """Every <color> of every XML file in the folder (colors.xml and onboarding_intro.xml today)."""
    table = {}
    for path in sorted((RES / folder).glob("*.xml")):
        for e in ET.parse(path).getroot().findall("color"):
            if e.get("name") in table:
                raise ResourceError(f"{folder}/{path.name}: color {e.get('name')} is defined twice")
            table[e.get("name")] = (e.text or "").strip()
    return table


class Palette:
    """The colours of one appearance: the night table over the light one."""

    def __init__(self, light, night=None):
        self.table = dict(light)
        self.table.update(night or {})

    def color(self, name, where, seen=()):
        if name in seen:
            raise ResourceError(f"{where}: color {name} refers to itself")
        if name not in self.table:
            raise ResourceError(f"{where}: @color/{name} does not exist")
        return self.value(self.table[name], f"color {name}", seen + (name,))

    def value(self, text, where, seen=()):
        text = text.strip()
        match = re.fullmatch(r"@color/(\w+)", text)
        if match:
            return self.color(match[1], where, seen)
        match = re.fullmatch(r"@android:color/(\w+)", text)
        if match:
            if match[1] not in ANDROID_COLORS:
                raise ResourceError(f"{where}: unknown {text}")
            return ANDROID_COLORS[match[1]]
        return parse_hex(text, where)


def build_colorsets(light, night):
    sets = {}
    day, dark = Palette(light), Palette(light, night)
    for name in sorted(light):
        sets[name] = (day.color(name, "colors.xml"), dark.color(name, "values-night/colors.xml"))
    unknown = sorted(set(night) - set(light))
    if unknown:
        raise ResourceError("values-night/colors.xml defines colours missing from values: " + ", ".join(unknown))
    return sets


def colorset_json(light, dark):
    def entry(c):
        r, g, b, a = c
        return {
            "color-space": "srgb",
            "components": {
                "red": f"0x{r:02X}",
                "green": f"0x{g:02X}",
                "blue": f"0x{b:02X}",
                "alpha": f"{a / 255:.3f}",
            },
        }

    return {
        "colors": [
            {"color": entry(light), "idiom": "universal"},
            {
                "appearances": [{"appearance": "luminosity", "value": "dark"}],
                "color": entry(dark),
                "idiom": "universal",
            },
        ],
        "info": INFO,
    }


# ---------------------------------------------------------------- vector drawables

KNOWN_VECTOR = {
    "width", "height", "viewportWidth", "viewportHeight", "alpha", "tint", "name",
    "autoMirrored", "tintMode",
}
KNOWN_GROUP = {"name", "rotation", "pivotX", "pivotY", "scaleX", "scaleY", "translateX", "translateY"}
KNOWN_PATH = {
    "name", "pathData", "fillColor", "strokeColor", "strokeWidth", "strokeLineCap",
    "strokeLineJoin", "strokeMiterLimit", "fillAlpha", "strokeAlpha", "fillType",
}
KNOWN_GRADIENT = {
    "type", "startX", "startY", "endX", "endY", "centerX", "centerY", "gradientRadius",
    "startColor", "centerColor", "endColor", "tileMode",
}
CURRENT = "current"  # a theme attribute: the colour the icon is drawn in


def num(text, where, default=None):
    if text is None:
        return default
    text = text.strip()
    for unit in ("dp", "dip", "px", "sp"):
        if text.endswith(unit):
            text = text[: -len(unit)]
    try:
        return float(text)
    except ValueError as error:
        raise ResourceError(f"{where}: not a number: {text!r}") from error


def fmt(x):
    x = round(x, 4)
    return str(int(x)) if x == int(x) else f"{x:g}"


def check_attrs(element, known, where):
    for key in element.attrib:
        if not key.startswith(ANDROID) or key[len(ANDROID) :] not in known:
            raise ResourceError(f"{where}: attribute {key} on <{element.tag}> is not supported")


class Converter:
    """One VectorDrawable to one SVG, drawn with one palette."""

    def __init__(self, name, root, palette, template):
        self.name, self.root, self.palette, self.template = name, root, palette, template
        self.defs, self.inks, self.counter = [], set(), 0

    def paint(self, text, where):
        """-> (SVG colour or None, alpha, resolved rgb or CURRENT). None means no paint."""
        text = text.strip()
        if text.startswith("?"):
            return "#000000", 1.0, CURRENT
        r, g, b, a = self.palette.value(text, where)
        if a == 0:
            return None, 0.0, None
        return ("#000000" if self.template else f"#{r:02X}{g:02X}{b:02X}"), a / 255, (r, g, b)

    def next_id(self, prefix):
        self.counter += 1
        return f"{prefix}{self.counter}"

    def color_of(self, element, attr, where):
        """The paint of a path's fill or stroke: a colour, or a gradient from aapt:attr."""
        value = element.get(ANDROID + attr)
        if value is not None:
            return self.paint(value, f"{where} {attr}")
        for holder in element.findall(AAPT + "attr"):
            if holder.get("name") == "android:" + attr:
                return self.gradient(holder, f"{where} {attr}")
        return None, 0.0, None

    def gradient(self, holder, where):
        children = list(holder)
        if len(children) != 1 or children[0].tag != "gradient":
            raise ResourceError(f"{where}: aapt:attr must hold one <gradient>")
        g = children[0]
        check_attrs(g, KNOWN_GRADIENT, where)
        kind = g.get(ANDROID + "type", "linear")
        stops = []
        for item in g.findall("item"):
            stops.append((num(item.get(ANDROID + "offset"), where), item.get(ANDROID + "color")))
        if not stops:
            for attr, offset in (("startColor", 0.0), ("centerColor", 0.5), ("endColor", 1.0)):
                if g.get(ANDROID + attr) is not None:
                    stops.append((offset, g.get(ANDROID + attr)))
        if len(stops) < 2:
            raise ResourceError(f"{where}: a gradient needs at least two colour stops")
        ident = self.next_id("grad")
        body = []
        for offset, color in stops:
            svg, alpha, rgb = self.paint(color, where)
            self.inks.add(rgb if svg else None)
            colour = svg or "#000000"
            extra = f' stop-opacity="{fmt(alpha)}"' if alpha != 1 else ""
            body.append(f'<stop offset="{fmt(offset)}" stop-color="{colour}"{extra}/>')
        if kind == "linear":
            a = {k: num(g.get(ANDROID + k), where, 0.0) for k in ("startX", "startY", "endX", "endY")}
            head = (
                f'<linearGradient id="{ident}" gradientUnits="userSpaceOnUse" '
                f'x1="{fmt(a["startX"])}" y1="{fmt(a["startY"])}" '
                f'x2="{fmt(a["endX"])}" y2="{fmt(a["endY"])}">'
            )
            tail = "</linearGradient>"
        elif kind == "radial":
            a = {k: num(g.get(ANDROID + k), where, 0.0) for k in ("centerX", "centerY", "gradientRadius")}
            head = (
                f'<radialGradient id="{ident}" gradientUnits="userSpaceOnUse" '
                f'cx="{fmt(a["centerX"])}" cy="{fmt(a["centerY"])}" r="{fmt(a["gradientRadius"])}">'
            )
            tail = "</radialGradient>"
        else:
            raise ResourceError(f"{where}: gradient type {kind} is not supported")
        self.defs.append(head + "".join(body) + tail)
        # A gradient is never one ink.
        self.inks.add(f"gradient:{ident}")
        return f"url(#{ident})", 1.0, "gradient"

    def path(self, p, where):
        check_attrs(p, KNOWN_PATH, where)
        data = p.get(ANDROID + "pathData")
        if not data:
            raise ResourceError(f"{where}: a path without pathData")
        attrs = [f'd="{" ".join(data.split())}"']
        fill, fill_a, fill_ink = self.color_of(p, "fillColor", where)
        if fill is None:
            attrs.append('fill="none"')
        else:
            self.inks.add(fill_ink)
            attrs.append(f'fill="{fill}"')
            opacity = fill_a * num(p.get(ANDROID + "fillAlpha"), where, 1.0)
            if opacity != 1:
                attrs.append(f'fill-opacity="{fmt(opacity)}"')
            if p.get(ANDROID + "fillType") == "evenOdd":
                attrs.append('fill-rule="evenodd"')
            elif p.get(ANDROID + "fillType") not in (None, "nonZero"):
                raise ResourceError(f"{where}: fillType {p.get(ANDROID + 'fillType')}")
        stroke, stroke_a, stroke_ink = self.color_of(p, "strokeColor", where)
        width = num(p.get(ANDROID + "strokeWidth"), where, 0.0)
        if stroke is not None and width > 0:
            self.inks.add(stroke_ink)
            attrs.append(f'stroke="{stroke}" stroke-width="{fmt(width)}"')
            opacity = stroke_a * num(p.get(ANDROID + "strokeAlpha"), where, 1.0)
            if opacity != 1:
                attrs.append(f'stroke-opacity="{fmt(opacity)}"')
            for key, svg in (("strokeLineCap", "stroke-linecap"), ("strokeLineJoin", "stroke-linejoin")):
                if p.get(ANDROID + key) is not None:
                    attrs.append(f'{svg}="{p.get(ANDROID + key)}"')
            if p.get(ANDROID + "strokeMiterLimit") is not None:
                attrs.append(f'stroke-miterlimit="{fmt(num(p.get(ANDROID + "strokeMiterLimit"), where))}"')
        return "<path " + " ".join(attrs) + "/>"

    def group_transform(self, g, where):
        v = {k: num(g.get(ANDROID + k), where, d) for k, d in (
            ("rotation", 0.0), ("pivotX", 0.0), ("pivotY", 0.0), ("scaleX", 1.0),
            ("scaleY", 1.0), ("translateX", 0.0), ("translateY", 0.0))}
        parts = []
        tx, ty = v["translateX"] + v["pivotX"], v["translateY"] + v["pivotY"]
        if tx or ty:
            parts.append(f"translate({fmt(tx)} {fmt(ty)})")
        if v["rotation"]:
            parts.append(f"rotate({fmt(v['rotation'])})")
        if v["scaleX"] != 1 or v["scaleY"] != 1:
            parts.append(f"scale({fmt(v['scaleX'])} {fmt(v['scaleY'])})")
        if v["pivotX"] or v["pivotY"]:
            if parts:
                parts.append(f"translate({fmt(-v['pivotX'])} {fmt(-v['pivotY'])})")
        return " ".join(parts)

    def children(self, parent, where):
        """The SVG of the children; a <clip-path> clips the siblings that follow it."""
        out, open_clips = [], 0
        for child in parent:
            if child.tag == "path":
                out.append(self.path(child, where))
            elif child.tag == "group":
                check_attrs(child, KNOWN_GROUP, where)
                inner = self.children(child, where)
                transform = self.group_transform(child, where)
                out.append(f'<g transform="{transform}">' if transform else "<g>")
                out.extend(inner)
                out.append("</g>")
            elif child.tag == "clip-path":
                check_attrs(child, {"name", "pathData"}, where)
                ident = self.next_id("clip")
                data = " ".join((child.get(ANDROID + "pathData") or "").split())
                if not data:
                    raise ResourceError(f"{where}: a clip-path without pathData")
                self.defs.append(f'<clipPath id="{ident}"><path d="{data}"/></clipPath>')
                out.append(f'<g clip-path="url(#{ident})">')
                open_clips += 1
            else:
                raise ResourceError(f"{where}: <{child.tag}> is not supported")
        out.extend("</g>" for _ in range(open_clips))
        return out

    def svg(self):
        where = f"drawable {self.name}"
        check_attrs(self.root, KNOWN_VECTOR, where)
        w, h = (num(self.root.get(ANDROID + k), where) for k in ("width", "height"))
        vw, vh = (num(self.root.get(ANDROID + k), where) for k in ("viewportWidth", "viewportHeight"))
        if None in (w, h, vw, vh):
            raise ResourceError(f"{where}: width, height and the viewport are required")
        body = self.children(self.root, where)
        alpha = num(self.root.get(ANDROID + "alpha"), where, 1.0)
        if alpha != 1:
            body = [f'<g opacity="{fmt(alpha)}">'] + body + ["</g>"]
        head = (
            f'<svg xmlns="http://www.w3.org/2000/svg" width="{fmt(w)}" height="{fmt(h)}" '
            f'viewBox="0 0 {fmt(vw)} {fmt(vh)}">'
        )
        defs = ["<defs>"] + self.defs + ["</defs>"] if self.defs else []
        return "\n".join([head] + defs + body + ["</svg>"]) + "\n"


def uses_night_colors(root, light, night):
    """True when a @color/ reference names a colour whose night value differs."""
    text = ET.tostring(root, encoding="unicode")
    return any(light.get(n) != night.get(n, light.get(n)) for n in set(re.findall(r"@color/(\w+)", text)))


def convert_drawables(light, night):
    """-> {name: (template, light svg, dark svg or None)}, skipped count, approximations."""
    day, dark = Palette(light), Palette(light, night)
    found, skipped, notes = {}, 0, []
    twins = {p.stem: p for p in sorted((RES / "drawable-night").glob("*.xml"))}
    for path in sorted((RES / "drawable").glob("*.xml")):
        name = path.stem
        try:
            root = ET.parse(path).getroot()
        except ET.ParseError as error:
            raise ResourceError(f"drawable {name}: {error}") from error
        if root.tag != "vector" or name in LEFT_OUT:
            skipped += 1
            twins.pop(name, None)
            continue
        twin = twins.pop(name, None)
        probe = Converter(name, root, day, False)
        probe.svg()
        inks = {i for i in probe.inks if i is not None}
        gradient = any(isinstance(i, str) and i.startswith("gradient:") for i in inks)
        template = root.get(ANDROID + "tint") is not None or (len(inks) <= 1 and not gradient)
        if template and twin is not None:
            template = False
            notes.append(f"{name}: has a night twin, kept as an original picture")
        if template:
            found[name] = (True, Converter(name, root, day, True).svg(), None)
            continue
        light_svg = Converter(name, root, day, False).svg()
        dark_svg = None
        if twin is not None:
            twin_root = ET.parse(twin).getroot()
            if twin_root.tag != "vector":
                raise ResourceError(f"drawable-night {name}: the night twin is not a <vector>")
            dark_svg = Converter(name, twin_root, dark, False).svg()
        elif uses_night_colors(root, light, night):
            dark_svg = Converter(name, root, dark, False).svg()
        if CURRENT in inks and len(inks) > 1:
            notes.append(f"{name}: mixes the theme ink with fixed colours; the theme ink is drawn black")
        found[name] = (False, light_svg, dark_svg)
    # A night twin of a left-out light file is dropped with it; one with no light file is a mistake.
    if twins:
        raise ResourceError("drawable-night has no light file for: " + ", ".join(sorted(twins)))
    return found, skipped, notes


def imageset_json(template, has_dark, name):
    images = [{"filename": f"{name}.svg", "idiom": "universal"}]
    if has_dark:
        images.append(
            {
                "appearances": [{"appearance": "luminosity", "value": "dark"}],
                "filename": f"{name}-dark.svg",
                "idiom": "universal",
            }
        )
    return {
        "images": images,
        "info": INFO,
        "properties": {
            "preserves-vector-representation": True,
            "template-rendering-intent": "template" if template else "original",
        },
    }


# ---------------------------------------------------------------- output


def write_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n", encoding="utf-8")


def main(argv):
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    out = Path(argv[1])
    texts, fallen = build_strings()
    light, night = read_colors("values"), read_colors("values-night")
    colorsets = build_colorsets(light, night)
    drawables, skipped, notes = convert_drawables(light, night)
    clash = sorted(f"color_{n}" for n in colorsets if f"color_{n}" in drawables)
    if clash:
        raise ResourceError("a drawable and a colour share a name: " + ", ".join(clash))

    out.mkdir(parents=True, exist_ok=True)
    write_json(out / "AndroidStrings.json", texts)
    catalog = out / "Android.xcassets"
    if catalog.exists():
        shutil.rmtree(catalog)
    write_json(catalog / "Contents.json", {"info": INFO})
    for name, (a, b) in colorsets.items():
        write_json(catalog / f"color_{name}.colorset" / "Contents.json", colorset_json(a, b))
    for name, (template, light_svg, dark_svg) in drawables.items():
        folder = catalog / f"{name}.imageset"
        write_json(folder / "Contents.json", imageset_json(template, dark_svg is not None, name))
        (folder / f"{name}.svg").write_text(light_svg, encoding="utf-8")
        if dark_svg is not None:
            (folder / f"{name}-dark.svg").write_text(dark_svg, encoding="utf-8")

    templates = sum(1 for t, _, _ in drawables.values() if t)
    en, ru = texts["en"], texts["ru"]
    print(
        f"android_resources: strings en={len(en['strings'])} ru={len(ru['strings'])} "
        f"(ru fell back to en: {fallen['fixed']} untranslatable, {len(fallen['missing'])} missing), "
        f"plurals={len(en['plurals'])}, arrays={len(en['arrays'])}, colours={len(colorsets)}, "
        f"template icons={templates}, original pictures={len(drawables) - templates}, "
        f"skipped files={skipped}",
        file=sys.stderr,
    )
    if fallen["missing"]:
        print("  translatable but missing in values-ru: " + ", ".join(fallen["missing"]), file=sys.stderr)
    originals = sorted(n for n, (t, _, _) in drawables.items() if not t)
    print("  original pictures: " + ", ".join(originals), file=sys.stderr)
    for note in notes:
        print("  note: " + note, file=sys.stderr)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except ResourceError as error:
        print(f"android_resources: {error}", file=sys.stderr)
        sys.exit(1)
