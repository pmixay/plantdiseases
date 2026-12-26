"""Russian account messages with matching HTML and plain-text alternatives."""

from __future__ import annotations

from html import escape

from app.mail import MailMessage

_CODE_TEXTS = {
    "signup": (
        "Подтвердите почту",
        "Чтобы завершить регистрацию, введите этот код в приложении PlantDiseases.",
    ),
    "reset": (
        "Сброс пароля",
        "Чтобы задать новый пароль, введите этот код в приложении PlantDiseases.",
    ),
    "add": (
        "Подтвердите адрес почты",
        "Чтобы привязать почту к аккаунту, введите этот код в приложении PlantDiseases.",
    ),
}
_GREETING = "Здравствуйте!"


def _message(
    *, to: str, title: str, intro: str, note: str, code: str | None = None, validity: str = ""
) -> MailMessage:
    paragraphs = (title, _GREETING, intro, code, validity, note)
    body = "\n\n".join(filter(None, paragraphs)) + "\n"
    code_block = ""
    if code is not None:
        code_block = f"""
        <div class="code" style="margin:32px 0 0;padding:28px 20px;border:1px solid #DCFCE7;
                                 background:#F0FDF4;border-radius:18px;font-size:0">
          <strong style="display:inline-block;vertical-align:middle;width:66%;min-width:205px;color:#15803D;
                         font:bold 54px/1.3 Arial,sans-serif;letter-spacing:2px">{escape(code)}</strong>
          <span style="display:inline-block;vertical-align:middle;font-size:15px;line-height:1.5;
                       white-space:nowrap">{escape(validity)}</span>
        </div>"""
    html = f"""<!doctype html>
<html lang="ru">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{escape(title)}</title>
  <style>
    @media only screen and (max-width:540px) {{
      .card {{ padding:28px 20px !important }}
      h1 {{ font-size:28px !important }}
      .code {{ padding:16px 10px !important; text-align:center }}
      .code strong {{ display:block !important; width:auto !important; min-width:0 !important;
                      font-size:42px !important }}
    }}
  </style>
</head>
<body style="margin:0;background:#F4FBF6;color:#052E16;font:16px/1.5 Arial,sans-serif">
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background:#F4FBF6">
<tr><td align="center" style="padding:44px 14px 52px">
  <table role="presentation" width="100%" cellspacing="0" cellpadding="0"
         style="max-width:560px;text-align:left;color:#052E16;font:16px/1.5 Arial,sans-serif">
    <tr><td style="padding:0 0 30px;font:bold 32px/1.2 Arial,sans-serif;
                   color:#16A34A;letter-spacing:-1.6px">PlantDiseases</td></tr>
    <tr><td class="card" style="padding:42px 44px;background:#fff;border:1px solid #E5E7EB;
                                border-radius:18px">
      <h1 style="margin:0 0 22px;font:normal 36px/1.2 Arial,sans-serif">{escape(title)}</h1>
      <p style="margin:0 0 18px">{_GREETING}</p>
      <p style="margin:0">{escape(intro)}</p>
      {code_block}
      <p style="margin:32px 0 0;color:#21412F;font-size:15px">{escape(note)}</p>
    </td></tr>
  </table>
</td></tr>
</table>
</body>
</html>"""
    return MailMessage(to=to, subject=f"PlantDiseases: {title}", body=body, html=html)


def code_message(*, purpose: str, to: str, code: str, minutes: int) -> MailMessage:
    title, intro = _CODE_TEXTS[purpose]
    return _message(
        to=to,
        title=title,
        intro=intro,
        code=code,
        validity=f"Действует {minutes} мин.",
        note="Никому не сообщайте код. Он одноразовый. Если вы не запрашивали код, удалите письмо.",
    )


def already_registered_message(*, to: str) -> MailMessage:
    """Sent instead of a code when the address already signs in to an account."""

    return _message(
        to=to,
        title="Эта почта уже зарегистрирована",
        intro="Этот адрес уже привязан к аккаунту PlantDiseases. Чтобы войти, используйте эту почту "
        "и пароль. Если забыли пароль, сбросьте его в приложении.",
        note="Если вы не пытались создать аккаунт или привязать почту, просто удалите письмо.",
    )
