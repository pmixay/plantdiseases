"""Bundle Android's bilingual questionnaire and offline cards without a second copy."""
import ast
import json
import re
import xml.etree.ElementTree as ET
from pathlib import Path

MAIN = Path(__file__).resolve().parents[1] / "android/app/src/main"
APP = MAIN / "java/com/plantdiseases/app"


def strings(folder):
    root = ET.parse(MAIN / "res" / folder / "strings.xml")
    return {
        item.attrib["name"]: "".join(item.itertext()).replace("\\'", "'")
        for item in root.findall("string")
        if item.attrib["name"].startswith("symptom_")
    }


def questionnaire():
    src = (APP / "ui/symptom/SymptomCheckerActivity.kt").read_text(encoding="utf-8")
    questions = []
    for chunk in src.split("Question(")[1:]:
        match = re.match(r'\s*"(\w+)",\s*R.string.(symptom_q_\w+),', chunk)
        if not match:
            continue
        options = re.findall(r'Option\("(\w+)",\s*R\.string\.(\w+)\)', chunk)
        questions.append(dict(id=match[1], label=match[2], options=[
            dict(id=k, label=v) for k, v in options
        ]))
    translations = [strings("values"), strings("values-ru")]
    if len(questions) != 5 or sum(len(q["options"]) for q in questions) != 29:
        raise ValueError("Review Android symptom questions and API contract")
    for lang in translations:
        for question in questions:
            for item in [question] + question["options"]:
                if not lang[item["label"]]:
                    raise ValueError(item["label"])
    return questions, translations


def literal(node):
    # Only the strings, integers, concatenations and lists in the Kotlin tables.
    if isinstance(node, ast.Constant) and type(node.value) in (str, int):
        return node.value
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add):
        return literal(node.left) + literal(node.right)
    if isinstance(node, ast.Call) and getattr(node.func, "id", "") == "listOf":
        return [literal(arg) for arg in node.args]
    raise ValueError("Unsupported Android care table expression")


def cards():
    src = (APP / "util/OfflineScanContent.kt").read_text(encoding="utf-8")
    cards, rules = {}, {}
    for key, kind, args in re.findall(
        r'"(\w+)" to (CareCard|CareRules)\((.*?)\n        \),', src, re.S
    ):
        call = ast.parse(f"{kind}({args})", mode="eval").body
        if kind == "CareCard":
            cards[key] = {kw.arg: literal(kw.value) for kw in call.keywords}
        else:
            days, light, low, high, en, ru, follow = map(literal, call.args)
            rules[key] = dict(days=days, light=light, humidity=f"{low}-{high}%",
                              actionEn=en, actionRu=ru, follow=follow)
    if len(cards) != 8 or cards.keys() != rules.keys():
        raise ValueError("Review Android care table format")
    for key, card in cards.items():
        for name in ("description", "treatment", "prevention"):
            for lang in ("En", "Ru"):
                if not card[name + lang]:
                    raise ValueError(key)
        card.update(rules[key])
    return cards


REPO = Path(__file__).resolve().parents[1]


def plans():
    # The plans screen: prices from the one catalogue the account service charges from,
    # daily limits from its default quota policy, the guest allowance from the app API and
    # whether checkout is open from Android's ProUi. Nothing of it is written in Swift.
    catalog = {}
    for line in (REPO / "account-server/app/billing/subscription_catalog.properties").read_text(
        encoding="utf-8"
    ).splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            key, value = line.split("=", 1)
            catalog[key.strip()] = value.strip()
    prices = {
        plan: dict(month=int(catalog[plan + ".month"]), year=int(catalog[plan + ".year"]))
        for plan in ("plus", "pro")
    }
    tree = ast.parse(
        (REPO / "account-server/app/services/entitlements.py").read_text(encoding="utf-8")
    )
    values = {}
    for node in tree.body:
        target = getattr(node, "target", None) or (getattr(node, "targets", None) or [None])[0]
        name = getattr(target, "id", None)
        if name in ("FEATURE_ORDER", "DEFAULT_FREE_LIMITS", "DEFAULT_PLUS_LIMITS",
                    "DEFAULT_PRO_LIMITS"):
            values[name] = ast.literal_eval(node.value)
    # The iPhone has no live scan, so its allowance is not part of the plans screen.
    features = [name for name in values["FEATURE_ORDER"] if name != "live_scan"]
    limits = {
        plan: {name: value for name, value in values[f"DEFAULT_{plan.upper()}_LIMITS"].items()
               if name != "live_scan"}
        for plan in ("free", "plus", "pro")
    }
    for plan, table in limits.items():
        if set(table) != set(features):
            raise ValueError("Review the quota policy of plan " + plan)
    server = (REPO / "server/main.py").read_text(encoding="utf-8")
    block = re.search(r"_GUEST_FEATURE_LIMITS = \{(.*?)\n\}", server, re.S)
    guest = {
        feature: int(default)
        for feature, default in re.findall(r'"(\w+)": max\(0, config\.get_int\("\w+", (\d+)\)\)',
                                           block[1] if block else "")
        if feature != "live_scan"
    }
    if set(guest) != set(features):
        raise ValueError("Review the guest allowance in server/main.py")
    pro_ui = (APP / "billing/ProUi.kt").read_text(encoding="utf-8")
    payments = re.search(r"PAYMENTS_OPEN = (true|false)", pro_ui)
    offered = re.search(r"const val ENABLED = (true|false)", pro_ui)
    if not payments or not offered or int(catalog.get("free", "0")) != 0:
        raise ValueError("Review ProUi.ENABLED, ProUi.PAYMENTS_OPEN and the price catalogue")
    return dict(currency=catalog["currency"], prices=prices, limits=limits, guest=guest,
                features=features, paymentsOpen=payments[1] == "true",
                plansOffered=offered[1] == "true")


if __name__ == "__main__":
    questions, labels = questionnaire()
    content = dict(questions=questions, labels=labels, cards=cards(), plans=plans())
    print(json.dumps(content, ensure_ascii=False, indent=2))
